import { Component } from '@angular/core';
import { ApiService } from '../../../services/api.service';

@Component({
    selector: 'app-mfa-enrollment',
    templateUrl: './mfa-enrollment.component.html',
    standalone: false
})
export class MfaEnrollmentComponent {

  public secret: string = '';
  public qr: string = '';
  public otp: string = '';
  public message: string = '';

  constructor(public api: ApiService) { }

  public begin(): void {
    this.api.mfa_enroll_begin().subscribe({
      next: (response: any) => { this.secret = response.secret; this.qr = response.qr_png_base64; this.message = ''; },
      error: (err: any) => { this.message = err.error?.message || 'Could not start enrollment.'; }
    });
  }

  public confirm(): void {
    this.api.mfa_enroll_confirm(this.otp).subscribe({
      next: (response: any) => { this.secret = ''; this.qr = ''; this.message = response.message; },
      error: (err: any) => { this.message = err.error?.message || 'Could not confirm enrollment.'; }
    });
  }
}
