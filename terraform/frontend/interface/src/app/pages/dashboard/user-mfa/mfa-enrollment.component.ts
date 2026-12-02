import { Component, OnDestroy } from '@angular/core';
import { HttpErrorResponse } from '@angular/common/http';
import { Subscription } from 'rxjs';
import { ApiService } from '../../../services/api.service';

type EnrollmentState = 'idle' | 'starting' | 'scan' | 'confirming' | 'done' | 'already_enrolled' | 'locked' | 'error';

/**
 * Lets the signed-in user set up the one-time password (TOTP) used to sign in
 * to SDC workstations. Calls the MFA repository's enrollment API; identity is
 * taken from the Cognito ID token by API Gateway, never from this component.
 */
@Component({
    selector: 'app-mfa-enrollment',
    templateUrl: './mfa-enrollment.component.html',
    styleUrls: ['./mfa-enrollment.component.less'],
    standalone: false
})
export class MfaEnrollmentComponent implements OnDestroy {

  public state: EnrollmentState = 'idle';
  public secret: string = '';
  public qr_png_base64: string = '';
  public otp: string = '';
  public message: string = '';

  private _subscriptions: Array<Subscription> = [];

  constructor(private api: ApiService) { }

  public get enabled(): boolean { return this.api.mfa_enroll_enabled; }

  public get qr_src(): string { return this.qr_png_base64 ? `data:image/png;base64,${this.qr_png_base64}` : ''; }

  public begin(): void {
    this.state = 'starting';
    this.message = '';
    this._subscriptions.push(
      this.api.mfa_enroll_begin().subscribe({
        next: (response: any) => {
          this.secret = response?.secret ?? '';
          this.qr_png_base64 = response?.qr_png_base64 ?? '';
          this.otp = '';
          this.state = 'scan';
        },
        error: (err: HttpErrorResponse) => {
          if (err.status === 409) { this.state = 'already_enrolled'; return; }
          this.fail(err, 'Could not start enrollment. Please try again later.');
        }
      })
    );
  }

  public confirm(): void {
    const otp = this.otp.trim();
    if (!otp) return;
    this.state = 'confirming';
    this.message = '';
    this._subscriptions.push(
      this.api.mfa_enroll_confirm(otp).subscribe({
        next: () => {
          this.clear_secret();
          this.state = 'done';
        },
        error: (err: HttpErrorResponse) => {
          if (err.status === 403) {
            // Wrong code: let the user try again with the same secret.
            this.otp = '';
            this.message = 'Incorrect one-time password. Please try again.';
            this.state = 'scan';
            return;
          }
          if (err.status === 429) {
            this.clear_secret();
            this.state = 'locked';
            return;
          }
          this.fail(err, 'Enrollment could not be confirmed.');
        }
      })
    );
  }

  public cancel(): void {
    this.clear_secret();
    this.message = '';
    this.state = 'idle';
  }

  private fail(err: HttpErrorResponse, fallback: string): void {
    this.clear_secret();
    // 401 means the authorizer rejected the token (usually an expired session).
    this.message = err.status === 401
      ? 'Your session has expired. Please refresh the page and sign in again.'
      : (err.error?.message || fallback);
    this.state = 'error';
  }

  // The secret is a credential; do not keep it in memory longer than needed.
  private clear_secret(): void {
    this.secret = '';
    this.qr_png_base64 = '';
    this.otp = '';
  }

  ngOnDestroy(): void {
    this.clear_secret();
    this._subscriptions.forEach(s => s.unsubscribe());
  }
}
