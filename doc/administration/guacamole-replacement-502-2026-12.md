# Guacamole 502 after instance replacement (December 2026)

## Summary

On 2026-12-04, a `terraform apply` of portal2 in dev replaced the Guacamole EC2
instance. Afterwards, `https://guacamole.sdc-dev.dot.gov` returned
**502 Bad Gateway** from inside the VPN.

The new instance's setup script (`terraform/backend/guacamole/user-data.sh`)
failed to install Java and guacd. Tomcat cannot start without Java, so nothing
listened on port 8080, the load balancer marked the instance unhealthy, and
every request got a 502.

The install failed because the RPM bundle in
`terraform/backend/guacamole/files/guacd-rpms/` contained older samba packages
than the ones already installed on the new DOT gold AMI. The fix was to remove
the outdated RPMs from the bundle so that `dnf` takes the matching versions
from the RHEL repositories.

## Why the instance was replaced

`aws_instance.guacamole` in `terraform/backend/guacamole/ec2.tf` reads its AMI
from the SSM parameter `/dot/latest/prod/rhel9-linux-ami`. DOT updated that
parameter to a newer gold image (`golden-ami-rhel9 2026-11-11T05-00-01.374Z`,
RHEL 9.9). A changed `ami` forces Terraform to replace the instance, which is
why the plan showed:

```
~ ami = (sensitive value) # forces replacement
```

Nothing in portal2 had to change for this to happen. Any apply after DOT
publishes a new gold AMI replaces the instance.

## What went wrong on the new instance

### 1. The bundled samba packages conflicted with the AMI

The setup script installs the whole bundle in one transaction:

```
dnf install -y --nogpgcheck /tmp/guacd-rpms/*.rpm
```

The bundle included samba **4.20.2** packages (dependencies of freerdp). The new
gold AMI already has samba **4.24.5** installed. `dnf` will not install the
older packages over the newer ones, and it rejects the entire transaction when
any part fails. The log on the instance (`/var/log/messages`, tag `user-data`)
showed:

```
Error:
 Problem 1: problem with installed package samba-ndr-libs-4.24.5-2.el9.x86_64
  - installed package samba-ndr-libs-4.24.5-2.el9.x86_64 obsoletes samba-common-libs < 4.24.5-2.el9
    provided by samba-common-libs-4.20.2-2.el9_5.1.x86_64 from @commandline
 Problem 2: problem with installed package samba-core-libs-4.24.5-2.el9.x86_64
  - cannot install both samba-common-4.20.2-2.el9_5.1.noarch from @commandline
    and samba-common-4.24.5-2.el9.noarch from @System
```

Java 25 is part of the same bundle, so it was not installed either.

### 2. The script continued anyway

`user-data.sh` does not stop when a command fails. It printed
"Guacamole Server and prerequisites: Done!" and carried on with the remaining
steps, so the failure was only visible in the log.

### 3. Resulting state

| Check | Result |
|---|---|
| ALB target health (`guacamole-alb`) | `unhealthy`, `Target.FailedHealthChecks` |
| Tomcat | Restarting in a loop: `JAVA_HOME=/usr/lib/jvm/java ... not defined correctly` |
| `/usr/lib/jvm` | Does not exist (no Java installed) |
| guacd | Not installed |
| Ports 8080 / 4822 | Nothing listening |
| Networking, IAM, S3 downloads, database settings | Working |

## How it was diagnosed

All checks were read-only:

1. `aws elbv2 describe-target-health` showed the target as unhealthy.
2. `aws ec2 get-console-output` showed that cloud-init finished.
3. SSM Run Command (`AWS-RunShellScript`) on the instance showed:
   - Tomcat failing because `JAVA_HOME` pointed at a missing directory;
   - `java-25-openjdk-devel` and `guacd` not installed;
   - the `dnf` samba conflict above, in the user-data log.

## The fix

### Test before changing anything

On the broken instance, the bundle was downloaded with the samba 4.20.2 RPMs
removed, and the install was simulated with `dnf install --assumeno`, which
reports what would happen and installs nothing.

- **First test:** no errors. The samba packages resolved to 4.24.5 from
  `rhel-9-baseos-rhui-rpms`. However, `dnf` also planned to **downgrade** three
  system packages to older versions in the bundle: `libpng`, `p11-kit` and
  `p11-kit-trust`.
- **Second test**, with the outdated `libpng` and `p11-kit-server` RPMs also
  removed: 220 packages to install, with no errors, conflicts or downgrades.
  Java 25, guacd, libguac and freerdp still install from the bundle at their
  original versions.

### RPMs removed from `files/guacd-rpms/`

| File | Reason |
|---|---|
| `samba-common-4.20.2-2.el9_5.1.noarch.rpm` | Conflicts with samba 4.24.5 on the AMI |
| `samba-common-libs-4.20.2-2.el9_5.1.x86_64.rpm` | Conflicts with samba 4.24.5 on the AMI |
| `samba-client-libs-4.20.2-2.el9_5.1.x86_64.rpm` | Conflicts with samba 4.24.5 on the AMI |
| `libsmbclient-4.20.2-2.el9_5.1.x86_64.rpm` | Conflicts with samba 4.24.5 on the AMI |
| `libwbclient-4.20.2-2.el9_5.1.x86_64.rpm` | Conflicts with samba 4.24.5 on the AMI |
| `libpng-1.6.37-15.el9_8.2.x86_64.rpm` | Would downgrade the AMI's libpng 1.6.37-17 |
| `p11-kit-server-0.25.3-3.el9.x86_64.rpm` | Would downgrade the AMI's p11-kit 0.26.4 |

The bundle went from 228 RPMs to 221. `dnf` now installs the missing samba
libraries and p11-kit-server from the RHEL repositories, at versions that match
the AMI.

## Deploying the fix

1. **Apply portal2.** `s3.tf` uploads every file in `files/`, so Terraform
   deletes the 7 removed RPMs from S3. This matters: the setup script downloads
   the whole S3 folder, so leftover copies would bring the conflict back.
2. **Replace the instance.** The setup script itself did not change, so a
   normal apply will not recreate the instance:

   ```
   terraform apply -replace=module.be.module.guacamole.aws_instance.guacamole -var=config_version="<version>" -var-file="env_vars/dev.tfvars"
   ```

3. **Wait about 10 minutes** for setup and the kernel-update reboot, then
   confirm the target is healthy:

   ```
   aws elbv2 describe-target-health --target-group-arn <guacamole-alb target group ARN>
   ```

4. **Commit the deletions.** The 7 files are tracked in git, so stage them with
   `git rm` (or `git add -A` on the folder).

## Known limitations and follow-ups

- **Rerunning `guacd-download/guacd-download.py` will add these RPMs back.** The
  script resolves dependencies on Red Hat's bare RHEL 9 image, not on the DOT
  gold AMI. Packages that the bare image lacks but the gold AMI has (such as
  samba) end up in the bundle at whatever version the bare image's repositories
  offer. After a rerun, repeat the `dnf install --assumeno` test on a gold-AMI
  instance and remove any RPM that conflicts or downgrades.
- **A future gold AMI can cause a different conflict.** Two changes would
  reduce the risk; neither has been made:
  - Add `ami` to `lifecycle.ignore_changes` on `aws_instance.guacamole` in
    `ec2.tf`, so a new gold AMI only takes effect when the instance is
    deliberately replaced.
  - Make `user-data.sh` stop with an error when `dnf install` fails, so a broken
    install does not report "Done!".
- **`guacd-download/README.md`** says to run the script only when `guac_version`
  changes. It does not mention gold AMI updates or this kind of conflict.
