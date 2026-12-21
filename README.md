# Proxmox Backup Server Client - Dockerized

[![Build and Publish Docker Image](https://github.com/Aterfax/pbs-client-docker/actions/workflows/docker-publish.yml/badge.svg)](https://github.com/Aterfax/pbs-client-docker/actions/workflows/docker-publish.yml)
![Docker Image Size (tag)](https://img.shields.io/docker/image-size/aterfax/pbs-client/latest)
![Docker Pulls](https://img.shields.io/docker/pulls/aterfax/pbs-client)

## **tl;dr?**

**Q:** What does this Docker image do? 

**A:** It lets you run the Proxmox Backup Server client and backup things from any directory mounted within ``/backups`` inside the container.

## Longer summary

Reading and using the ``docker-compose\docker-compose.yml`` and example ``.env.example`` file should be illustrative on how to use this container. 

There are also various helper scripts available when using the shell inside the container.
Run ``pbs-helpers`` inside the container for the list with descriptions, or see
[Helper Scripts](#helper-scripts) below.

For more in depth instructions, see: [Using-the-DockerHub-provided-image](#Using-the-DockerHub-provided-image)

## Table of Contents

- [Features](#Features)
- [Quickstart](#Quickstart)
- [Configuration](#Configuration)
- [FAQ](#FAQ)
- [Troubleshooting](#Troubleshooting)
- [Contributing](#Contributing)
- [License](#License)

## Features

* **Multiarch compatible** - Runs on ``x86_64`` and ``arm64``.
* **Containerized PBS Client** - Runs Proxmox Backup Server client in a Docker container.
* **Automated Backup Scheduling** - Fully configurable via `CRON_SCHEDULE` and optional `CRON_BACKUP_ONLY`.
* **Secure Backups** - Supports encrypted backups with `PBS_ENCRYPTION_PASSWORD` or unencrypted mode if needed.
* **API Key Support** - Use `PBS_API_KEY_NAME` / `PBS_API_KEY_SECRET` instead of PBS username/password.
* **Namespace Support** - Target specific PBS datastore namespaces with `PBS_DATASTORE_NS`.
* **Customizable Backup Options** - Append extra PBS CLI options via `PBS_BACKUP_CMD_APPEND_EXTRA_OPTS` and restore options via `PBS_RESTORE_CMD_APPEND_EXTRA_OPTS`.
* **Healthchecks.io Integration** - Optional monitoring via self-hosted or central Healthchecks.io.
* **Email Notifications** - Optional success/failure notifications via SMTP configuration.
* **S3 Sources (highly experimental, separate image)** - Back up S3 buckets/prefixes mounted read-only via rclone FUSE for the duration of each run. Only in the `*-experimental-s3` image tags, never in the standard image. See [S3 sources](#s3-sources-highly-experimental).
* **Bash based ``pre.d`` and ``post.d`` user hooks** - Optional user supplied bash scripts can run before or after backup.
* **Timezone Configurable** - Set container timezone with `TZ`.
* **S6-based Supervision** - Long-running container managed with s6, optional mail service, and clean logging.

## Quickstart

### Prerequisites

* You are running a platform which supports Docker and you have Docker installed on your system. i.e. a Linux machine or cloud VM. You can download it from [here](https://www.docker.com/get-started).
* You understand how to bind mount / volume mount in docker.


### Using the DockerHub provided image

> [!WARNING]  
> It is possible, but highly discouraged for you to make unencrypted backups by setting `UNENCRYPTED=1` in your ``.env`` file. This will bypass the automatic key generation process but **this is a bad idea** as the backed-up data will be stored in plaintext. This means that the owner of the PBS backup server you are backing up to will have full access to explore the backed-up content.

> [!NOTE]  
> If you use the central Healthchecks.io instance you must the ``.env`` variable ``HEALTHCHECKS_SELF_HOSTED=false`` or checks will not work.


* Run the image with the provided docker-compose file after amending it and the ``.env`` file where needed.
  * If allowing the container to conduct an auto setup, don't set a  ``PBS_ENCRYPTION_PASSWORD`` value yet as the container first run will autogenerate one for you.
  * Supply your desired ``master-public.pem``, ``master-private.pem`` and ``encryption-key.json`` files with a matching ``PBS_ENCRYPTION_PASSWORD`` or allow the container to automatically generate these for you on first run. To run without a master key, set ``PBS_MASTER_KEY=off`` before first run; see [Master key](#master-key) below.
  * The required permissions in your PBS server instance for an API key will be "DatastoreBackup" and "DatastoreReader" on the appropriate path. Or you can supply a username and password combination which has these permissions - this is not recommended!
  * bind mount the folders or volumes you wish to backup into the container's ``/backups`` directiory.
* **If you do allow automatic generation, passwords will be echoed to the container logs only once during first run!** Ensure you do not restart the container before saving these values.
  * **Treat first-run logs as secret material.** Generated encryption and master key passwords appear in plaintext, so shipping logs to Loki, ELK, CloudWatch or syslog stores the passwords there for anyone with log access. Save them securely, purge the first-run logs and restrict access, or supply your own keys and passwords via the environment so nothing is printed.
* Backup the ``master-public.pem``, ``master-private.pem`` and ``encryption-key.json`` files and passwords to a separate storage system accessible even if the machine / system being backed up or restored becomes inaccessible. Without the encryption key and password, encrypted backups cannot be restored unless the master private key and its password are available.
* Populate the environment file with the correct ``PBS_ENCRYPTION_PASSWORD`` value from the container logs or from your provided ``pem`` /  ``encryption-key.json`` files.
* Restart the container and check the logs to confirm a successful backup.
  * You can start a backup with the ``backupnow`` command from inside the container, i.e. ``docker exec -it pbs-client backupnow``
* If you need to run custom bash scripts before or after the backup completes, you can supply these with the ``$PRE_HOOK_DIR`` and ``POST_HOOK_DIR`` mechanism / directories. A failing pre-backup hook blocks the backup by default, since hooks typically prepare the data being backed up; set ``PRE_HOOKS_MUST_SUCCEED=0`` to back up despite pre-hook failures. Only one backup runs at a time: a run started while another is in progress exits with code 75 without sending failure notifications. See the ``.env.example`` and ensure you mount the required directories within the container in the ``docker-compose.yml``.
* Review the other helper scripts with ``pbs-helpers`` from the container terminal; each one also takes ``--help`` for a full description. See [Helper Scripts](#helper-scripts).


### Using a self built image

* Navigate to the ``docker`` subdirectory and run the command ``docker build -t $USER/pbs-client .``
* Take a note of the final line of this command's output e.g. :

        => => naming to docker.io/myusername/pbs-client

* Amend the [docker-compose/docker-compose.yml](docker-compose/docker-compose.yml) image line to: 
  
        image: myusername/pbs-client

* You can now follow the instructions as per the [Using the DockerHub provided image](#Using-the-DockerHub-provided-image) section.


### Hardened compose profile

[docker-compose/docker-compose.hardened.yml](docker-compose/docker-compose.hardened.yml) is an example for the standard image with the container locked down as far as it can be while still backing up, restoring, running cron and sending mail. Use it instead of the standard compose file, amending image, volumes and `.env` the same way. It sets:

* `read_only: true`: the root filesystem is read-only, so a compromised process cannot persist changes to the image. The paths the container writes at runtime are tmpfs mounts: `/run` (s6, needs `exec`), `/tmp` (backup markers and lock), `/etc/cron.d` (generated cron entry), `/etc/nullmailer` (generated relay config, which contains the SMTP password, so tmpfs also keeps it off disk) and the nullmailer spool. The config volume stays writable for keys and `cron.log`.
* `cap_drop: [ALL]` with none added back. Combined with `no-new-privileges`, added capabilities would not be effective for root processes anyway, so the profile does not pretend otherwise. The consequence is that root in the container has no `DAC_OVERRIDE`: the config directory must be owned by root (`chown -R 0:0 ./pbsconfig`) and backup sources must be readable by root, or the container will fail to write `cron.log` and keys, or to read restrictive files.
* `no-new-privileges:true`, so processes cannot gain privileges via setuid binaries or file capabilities.
* Backup sources mounted `:ro`, so the container cannot modify or delete the data it backs up. Change a mount to read-write only if you restore into it with `restore-backup`.
* `pids_limit` to bound fork bombs and runaway hooks, and capped log rotation. No memory limit is set by default because client memory use scales with archive size; the file shows where to add one.
* The image `HEALTHCHECK` is inherited unchanged.

Trade-offs and limits:

* This profile is for the standard image only. The experimental S3 variant needs `/dev/fuse` and `SYS_ADMIN` to mount FUSE, which this profile deliberately drops, so S3 sources must use the standard compose file with its documented AppArmor profile.
* The container still runs as root. Full non-root operation is a much larger change (s6 services, cron, nullmailer and key file ownership all assume root) and is not attempted here; the profile instead removes the privileges root would normally carry.
* Restoring is the exception: archive extraction sets file ownership, which needs the `CHOWN` capability, and `no-new-privileges` prevents added capabilities taking effect for root. Restores of root-owned files work as-is; to restore files owned by other users, temporarily remove `security_opt` and add `cap_add: [CHOWN]` (and make the restore target writable) for the restore, then revert. Backups are unaffected.
* Hooks run under the same restrictions. A hook that writes outside `/tmp`, the config volume or its own mounts, or that needs extra capabilities, will fail; mount what it needs explicitly.
* With a read-only root filesystem the container cannot update `/etc/localtime` or `/etc/mailname` and logs a warning instead. The `TZ` environment variable still applies; bind-mount a zoneinfo file over `/etc/localtime` if you need that changed as well.

## Configuration

### Secrets from files

Secrets do not have to be plain environment variables. `PBS_PASSWORD_FILE`, `PBS_API_KEY_SECRET_FILE` and `PBS_ENCRYPTION_PASSWORD_FILE` read the secret from a file instead, for example a Docker secret mounted at `/run/secrets/...`, which keeps it out of your `.env` file and git history. Clear the plain variable when using its `_FILE` variant: if both are set the plain variable wins and a warning is logged. The PBS client also natively supports `_FD` and `_CMD` variants of `PBS_PASSWORD` and `PBS_ENCRYPTION_PASSWORD` (read from a file descriptor, or from a command's stdout); precedence is plain, then `_FD`, then `_FILE`, then `_CMD`, and the API key secret variables win over the password variables. An unreadable `_FILE` or invalid `_FD` fails startup checks with an error naming the variable. No encryption password source only warns, since first run generates one for you to save; an encryption source set alongside `UNENCRYPTED=1` warns as unused.

### Master key

The PBS client supports an optional RSA master key pair. If ``master-public.pem`` is present in the container config directory (``/root/.config/proxmox-backup/``), every snapshot also stores ``rsa-encrypted.key``: a copy of your backup encryption key, encrypted with the master public key. Anyone holding ``master-private.pem`` and its password can recover the encryption key from any such snapshot, which is useful if the encryption key is lost, but it is also a second decryption route for every backup. It only provides independent recovery if ``master-private.pem`` is moved offline, away from the machine and the backup server; left beside ``encryption-key.json`` it adds exposure without adding recovery options. See the [PBS backup client documentation](https://pbs.proxmox.com/docs/backup-client.html) for how master keys work.

The ``PBS_MASTER_KEY`` environment variable controls this:

* **Unset or ``PBS_MASTER_KEY=on`` (the default):** the previous behaviour, unchanged. A master key pair is generated on first run if neither file exists, and an existing pair is kept and used. The generated master key password is echoed to the container logs once, like the encryption key password. Copy ``master-private.pem`` and its password offline and consider removing the private key from the container config directory afterwards.
* **``PBS_MASTER_KEY=off``:** never generate a pair. If ``master-public.pem`` exists it is renamed aside to ``master-public.pem.disabled`` (never deleted, and never overwriting an existing file) so new backups stop embedding ``rsa-encrypted.key``. ``master-private.pem`` is left untouched.

Nothing changes unless you opt out. To opt out, on a fresh or an existing install, set ``PBS_MASTER_KEY=off`` and restart the container (before first run on a fresh install, so no pair is generated). Note that snapshots taken while a master public key was present still contain ``rsa-encrypted.key``; they keep it until those snapshots are pruned, so keep ``master-private.pem`` protected for as long as such snapshots exist.

If exactly one of ``master-private.pem`` and ``master-public.pem`` exists, key setup fails with an error rather than guessing, except in ``off`` mode where a lone public key is renamed aside as above. Any other ``PBS_MASTER_KEY`` value also fails startup key setup without generating anything.

### S3 sources (highly experimental)

> **Warning: highly experimental.** S3 support ships only in a separate, clearly delineated image family, `latest-experimental-s3` (plus dated and per-architecture equivalents, for example `2026-12-20-experimental-s3`, `amd64-latest-experimental-s3`, `arm64-latest-experimental-s3`), on both Docker Hub (`aterfax/pbs-client`) and GHCR (`ghcr.io/aterfax/pbs-client`). The standard tags (`latest`, dated, `amd64-*`, `arm64-*`) are unaffected and contain neither rclone nor fuse3; setting `S3_SOURCES` on a standard image fails startup validation rather than silently doing nothing. Expect breakage, verify restores, and do not rely on this as your only backup of a bucket.


S3 buckets or prefixes can be backed up by mounting them read-only with [rclone](https://rclone.org/s3/) for the duration of each backup run. Nothing is staged on local disk, which suits buckets larger than the available storage. Each source becomes a normal `.pxar` archive in the same snapshot as any `/backups` directories, plus a manifest archive recording the object listing.

Configuration is a mounted rclone config (endpoint, region, path-style and credentials live there, so several endpoints need no extra variables) plus a source list:

```ini
# rclone.conf, mounted read-only at /run/secrets/rclone.conf
# Use a read-only access key: list and get only, no put/delete.
[myremote]
type = s3
provider = Other
env_auth = false
access_key_id = REPLACE_ME
secret_access_key = REPLACE_ME
endpoint = https://s3.example.com
region = us-east-1
force_path_style = true
```

```bash
S3_SOURCES=photos=myremote:mybucket/photos,docs=myremote:docs
RCLONE_CONFIG_FILE=/run/secrets/rclone.conf
```

Each source mounts at `/backups/s3-<name>` during the run and is unmounted afterwards. Any mount or manifest failure aborts the backup through the normal email/healthcheck failure signalling, rather than backing up an empty mountpoint as if the bucket were empty.

The container needs extra permissions for FUSE, measured as the minimum on AppArmor and SELinux hosts. On AppArmor hosts, install the profile included in this repository at [`docker-compose/apparmor-pbs-fuse-min`](docker-compose/apparmor-pbs-fuse-min) on the Docker host first; that file carries the install commands at the top.

```yaml
devices:
  - /dev/fuse
cap_add:
  - SYS_ADMIN
# AppArmor hosts only: install docker-compose/apparmor-pbs-fuse-min
# on the host (see that file), which allows only fuse.rclone mounts
# under /backups/s3-*/. apparmor:unconfined is not sufficient on
# Ubuntu: the host fusermount3 profile still restricts mountpoints
# to paths such as /tmp and home directories, denying /backups.
security_opt:
  - apparmor=pbs-fuse-min
```

SELinux hosts need nothing extra.

Behaviour worth knowing:

* **Change detection.** `--change-detection-mode=metadata` is appended by default when S3 sources are enabled, so unchanged objects are not re-downloaded every run. It trusts size plus modification time, so a same-size overwrite within the endpoint's mtime granularity (typically one second) can be missed. `S3_CHANGE_DETECTION_MODE=data|legacy` re-reads everything. The mode applies to every archive in the snapshot, including local directories, and switches them to split mpxar/ppxar format. An explicit mode in `PBS_BACKUP_CMD_APPEND_EXTRA_OPTS` wins.
* **Manifest.** `S3_MANIFEST_MODE=basic` (default) records path, size and tier from the listing; `metadata` additionally HEADs every object to capture content-type, user metadata and MD5 where available; `off` disables it. Object tags and ACLs are not captured either way.
* **Key conflicts.** A key that is both a file and a prefix (`a` and `a/b`) is silently dropped by the FUSE mount, so the manifest listing is checked for this and for `//` in keys, and the backup aborts rather than backing up a subset. `S3_ALLOW_KEY_CONFLICTS=1` downgrades this to a warning. Empty-prefix marker objects are invisible and do not survive a round trip. Manifest mode `off` also disables the conflict check.
* **Consistency.** Listing-time, not transactional: objects changed or deleted mid-run may error or be captured torn, as with a live filesystem. Current objects only; bucket version history is not backed up, PBS snapshots provide the history.
* **Restore** is manual for now: extract the archive with `restore-backup`, then `rclone sync` the extracted tree back to the bucket with separate write credentials, dry-run first.

This feature is highly experimental. It has been tested end to end against a real PBS server with a local S3 endpoint: backup, unchanged re-run reusing all object data via metadata change detection, and restore with matching checksums. It has not been tested against a production S3 provider.

### Common post installation configuration actions

To be filled in.

### Table of available container environment variables

The following environment variables can be configured to customize the behavior of the Docker container:

| Variable Name                         | Default Docker Compose Value           | Valid Values                       | Description                                                          |
| ------------------------------------- | -------------------------------------- | ---------------------------------- | -------------------------------------------------------------------- |
| **PBS_ENCRYPTION_PASSWORD**           | `CHANGE_ME`              | A string                           | Required: Password for encrypting backups.                           |
| **PBS_ENCRYPTION_PASSWORD_FILE**      | *(unset)*                | Path to a readable file            | Optional: Read the encryption password from a file, e.g. a Docker secret. Plain variable wins if both are set. See [Secrets from files](#secrets-from-files). |
| **PBS_ENDPOINT**                      | `pbs.mydomain.com`                     | Valid hostname or IP               | Required: PBS server endpoint.                                       |
| **PBS_DATASTORE**                     | `test-datastore`                       | Any valid PBS datastore name       | Required: Target datastore on the PBS server.                        |
| **CRON_SCHEDULE**                     | `0 */4 * * *`                          | Any valid cron expression          | Required: Schedule for automatic backups.                            |
| **CRON_BACKUP_ONLY**                  | `0`                                    | `0` or `1`                         | Optional: `1` to skip backup on startup, `0` to run immediately.     |
| **UNENCRYPTED**                       | `0`                                    | `0` or `1`                         | Optional: `1` to allow unencrypted backups (not recommended).        |
| **PBS_MASTER_KEY**                    | `on` (when unset)                      | `on`, `off`, or unset              | Optional: RSA master key behaviour. Unset or `on` is the default and preserves previous behaviour, generating a pair if missing; `off` is the explicit opt-out, never generates, and renames an existing `master-public.pem` aside so backups stop embedding `rsa-encrypted.key`. See [Master key](#master-key). |
| **PBS_API_KEY_NAME**                  | `username@pam!test`                    | Valid PBS API key name             | Optional: API key name; preferred over PBS_USER/PBS_PASSWORD.        |
| **PBS_API_KEY_SECRET**                | `00000000-0000-0000-0000-000000000000` | Valid PBS API key secret           | Optional: Secret for PBS_API_KEY_NAME.                               |
| **PBS_API_KEY_SECRET_FILE**           | *(unset)*                | Path to a readable file            | Optional: Read the API key secret from a file, e.g. a Docker secret. Plain variable wins if both are set. |
| **PBS_USER**                          | *(empty)*                              | PBS username                       | Optional: Only required if API key is not set.                       |
| **PBS_PASSWORD**                      | *(empty)*                              | PBS password                       | Optional: Only required if API key is not set.                       |
| **PBS_PASSWORD_FILE**                 | *(unset)*                              | Path to a readable file            | Optional: Read the PBS password from a file, e.g. a Docker secret. Plain variable wins if both are set. |
| **PBS_FINGERPRINT**                   | *(empty)*                              | SHA1 fingerprint                   | Optional: Required if using a self-signed SSL certificate.           |
| **PBS_DATASTORE_NS**                  | `test`                                 | Any string                         | Optional: Namespace within datastore.                                |
| **PBS_BACKUP_CMD_APPEND_EXTRA_OPTS**  | *(empty)*                              | Any valid PBS CLI option           | Optional: Extra options appended to `proxmox-backup-client backup`. Word-split on spaces; quoting is not honoured, so option values containing spaces cannot be passed this way. |
| **PBS_RESTORE_CMD_APPEND_EXTRA_OPTS** | *(empty)*                              | Any valid PBS CLI option           | Optional: Extra options appended to `proxmox-backup-client restore` by `restore-backup`. Word-split on spaces; quoting is not honoured, so option values containing spaces cannot be passed this way. |
| **HEALTHCHECKSUUID**                  | `00000000-0000-0000-0000-000000000000` | Valid UUID                         | Optional: Healthchecks.io UUID for monitoring.                       |
| **HEALTHCHECKSHOSTNAME**              | `https://healthchecks.mydomain.com`    | Valid URL                          | Optional: Healthchecks.io host.                                      |
| **HEALTHCHECKS_SELF_HOSTED**          | `true`                                 | `true` or `false`                  | Optional: Whether Healthchecks.io is self-hosted.                    |
| **HEALTHCHECKS_PING_ENDPOINT_DIR**    | *(empty / ping default)*               | Any string                         | Optional: Subdirectory for ping endpoint; defaults to `ping`.        |
| **TZ**                                | `Etc/UTC`                              | Any valid timezone string          | Container timezone.                                                  |
| **SMTP_HOST**                         | `smtp.mydomain.com`                    | Valid SMTP hostname                | Optional: SMTP server to use for email notifications.                |
| **SMTP_PORT**                         | `587`                                  | Valid port number                  | Optional: SMTP server port.                                          |
| **SMTP_USER**                         | `backup@mydomain.com`                  | Valid email/user                   | Optional: SMTP server username.                                      |
| **SMTP_PASSWORD**                     | `supersecret`                          | Valid password                     | Optional: SMTP server password.                                      |
| **SMTP_FROM**                         | `backup@mydomain.com`                  | Valid email                        | Optional: From address for notifications.                            |
| **SMTP_TO**                           | `admin@mydomain.com`                   | Valid email                        | Optional: Recipient of notifications.                                |
| **SMTP_TLS**                          | `true`                                 | `true` or `false`                  | Optional: Use TLS for SMTP.                                          |
| **SMTP_STARTTLS**                     | `false`                                | `true` or `false`                  | Optional: Use STARTTLS for SMTP.                                     |
| **EMAIL_ON_SUCCESS**                  | `0`                                    | `0` or `1`                         | Optional: Send email if backup succeeds.                             |
| **EMAIL_ON_FAILURE**                  | `1`                                    | `0` or `1`                         | Optional: Send email if backup fails.                                |
| **WEBHOOK_URL**                      | *(unset)*                              | Valid `http://` or `https://` URL  | Optional: POST a webhook notification after each backup. May contain a secret token; it is never logged. See the webhook section below. |
| **WEBHOOK_ON_SUCCESS**               | `0`                                    | `0` or `1`                         | Optional: Send webhook if backup succeeds.                           |
| **WEBHOOK_ON_FAILURE**               | `1`                                    | `0` or `1`                         | Optional: Send webhook if backup fails.                              |
| **WEBHOOK_TEMPLATE**                 | *(unset)*                              | Template string                    | Optional: Payload template with `{status}`, `{hostname}`, `{datastore}`, `{namespace}`, `{timestamp}`, `{duration_seconds}` and `{message}` placeholders. Default is a JSON object with those fields. |
| **WEBHOOK_CONTENT_TYPE**             | `application/json` / `text/plain`      | MIME type                          | Optional: Content-Type for the webhook POST. Defaults to JSON without a template, plain text with one. |
| **WEBHOOK_AUTH_HEADER**              | *(unset)*                              | Header line                        | Optional: Extra header, e.g. `Authorization: Bearer <token>`. Never logged. |
| **WEBHOOK_TIMEOUT_SECONDS**          | `10`                                   | Positive whole number              | Optional: Seconds to wait for the webhook endpoint. One attempt, no retries; a failure never changes the backup outcome. |
| **PRE_HOOK_DIR**                      | `/hooks/pre.d`                         | Any non-empty string (folder path) | Optional: Directory containing bash script pre-backup hooks to run.  |
| **POST_HOOK_DIR**                     | `/hooks/post.d`                        | Any non-empty string (folder path) | Optional: Directory containing bash script post-backup hooks to run. |
| **PRE_HOOKS_MUST_SUCCEED**           | `1`                                    | `0` or `1`                         | Optional: `1` blocks the backup when a pre-backup hook fails, so stale or partial dumps are not backed up as success. Set `0` to back up despite pre-hook failures. |
| **HOOK_TIMEOUT**                      | `300`                                  | Any valid whole number             | Optional: The maximum time in seconds all hooks are allowed to take. |
| **HEALTHCHECK_STALE_BACKUP_FAILS**   | `0`                                    | `0` or `1`                         | Optional: `1` makes the Docker healthcheck fail when the last successful backup is stale or missing, except while a backup is in progress. By default a stale backup is only reported in the healthcheck output, so orchestrators do not restart the container over a backup problem a restart cannot fix. |
| **HEALTHCHECK_MAX_BACKUP_AGE_HOURS** | `48`                                   | Any valid whole number             | Optional: Age in hours after which the last successful backup counts as stale for the healthcheck report. |
| **S3_SOURCES**                        | *(unset)*                              | `name=remote:bucket[/prefix]`, comma-separated | Optional, highly experimental, `*-experimental-s3` image only: S3 sources to mount read-only during backups. See [S3 sources](#s3-sources-highly-experimental). |
| **RCLONE_CONFIG_FILE**                | *(unset)*                              | Path to a readable file            | Required with S3_SOURCES: rclone config defining the remotes, with read-only credentials. |
| **S3_MANIFEST_MODE**                  | `basic`                                | `off`, `basic` or `metadata`       | Optional: Object listing manifest stored in the snapshot. `off` also disables key-conflict detection. |
| **S3_CHANGE_DETECTION_MODE**          | `metadata`                             | `metadata`, `data` or `legacy`     | Optional: PBS change detection mode appended when S3 sources are enabled. |
| **S3_MOUNT_TIMEOUT**                  | `60`                                   | Any valid whole number             | Optional: Seconds to wait for each S3 mount to become ready. |
| **S3_ALLOW_KEY_CONFLICTS**            | `0`                                    | `0` or `1`                         | Optional: `1` backs up the representable subset despite file/prefix key conflicts, with a warning. |

## Helper Scripts

Utility scripts are available within the container shell to assist with backup management, restoration and monitoring. Their source is at [`docker/src/helper_scripts`](https://github.com/Aterfax/pbs-client-docker/tree/main/docker/src/helper_scripts).

> [!NOTE]
> These commands must be run within the container. i.e. start a terminal in the container:
> ``docker exec -it container_name bash``
>
> Run ``pbs-helpers`` for this list inside the container, and any helper with ``-h`` or ``--help`` for its full description, options and examples. Asking for help never starts a backup or a restore, and unknown arguments are an error rather than being ignored.

**Backup & Restore:**

* **`backupnow`** - Runs an immediate manual backup, exactly as the scheduled backup does (hooks, notifications, last-success marker), even if `CRON_BACKUP_ONLY=1` skipped the initial backup. Exits non-zero if the backup fails.
* **`restore-backup`** - Restores one archive file from a backup snapshot. Interactive by default (choose a snapshot, an archive file and a target, then confirm the exact command; end of input or answering anything other than Enter/y/yes aborts). It also runs non-interactively, e.g. ``restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx /tmp/restored-data``. Directory archives (`.pxar.didx`) are extracted into a target directory, which may be any writable path and is created if missing; other archives (such as `index.json.blob` or `rsa-encrypted.key.blob`) are restored to a target file. `--allow-existing-dirs`, `--overwrite` and `--pattern GLOB` are passed to the PBS client.
* **`lastbackup`** - Shows when the last successful backup in this container finished, or that none has succeeded since the container started. This is a container-local marker, not a query of the server; use `list-all-backups` for the snapshots actually on the server.
* **`healthcheck`** - The Docker `HEALTHCHECK` probe. It reports whether the cron scheduler is running and when the last successful backup finished. It fails only when the container itself is broken (cron not running and no backup in progress). Cron starts only after the start-up backup completes, and that first backup can run far longer than the healthcheck start period, so the probe passes while the start-up backup or a `proxmox-backup-client` process is running; otherwise an orchestrator enforcing the health deadline (for example Docker Swarm) would kill the container mid-backup and restart-loop it. A failed or stale backup is reported in the healthcheck output, visible in `docker inspect`, but does not mark the container unhealthy, so orchestrators do not restart it over a backup problem a restart cannot fix. Set `HEALTHCHECK_STALE_BACKUP_FAILS=1` to opt in to stale backups failing the probe, except while a backup is in progress.

**Inspecting backups:**

* **`list-all-backups`** - Lists backup snapshots in the configured namespace, oldest first, with their size, e.g. ``host/pbs-client/2026-01-01T00:00:00Z  1.00 MiB``.
* **`list-all-backup-files`** - Lists the archive files in every backup snapshot, grouped by snapshot.
* **`list-backup-files`** - Lists the archive files in one backup snapshot, chosen from a menu or given as an argument, e.g. ``list-backup-files host/pbs-client/2026-01-01T00:00:00Z``.

The three listing helpers and the `restore-backup` menu show only snapshots whose backup ID is this container's hostname by default, because that is the ID the scheduled backup creates. After recreating the container under a new hostname, or to restore another host's backup, use `--all` to show every backup ID in the namespace or `--backup-id ID` for a specific one. The namespace is `PBS_DATASTORE_NS` unless `--ns NS` is given (`--ns ''` for the root namespace); snapshots in other namespaces are not shown. If `PBS_BACKUP_CMD_APPEND_EXTRA_OPTS` sets `--backup-id` or `--ns` for the scheduled backup, pass the same values to the helpers. If PBS cannot be reached or rejects the request, these helpers exit non-zero with the client's error, rather than looking like an empty datastore.

**Information and internal helpers:**

* **`pbs-helpers`** - Lists the helper commands with a one-line description of each. ``pbs-helpers restore-backup`` shows that helper's full help.
* **`send-mail-notification`** - Internal: queues a backup success/failure email via nullmailer. The backup service calls it after each backup; it does nothing when `SMTP_HOST` is not set.
* **`send-webhook-notification`** - Internal: POSTs a backup success/failure webhook when `WEBHOOK_URL` is set. The backup service calls it after each backup.
* **`test-notification`** - Sends a `TEST` webhook using the current `WEBHOOK_URL` configuration, to verify the endpoint, template and auth header without running a backup.
* **`helper-common-functions`**, **`logger_function`** and **`cron-validation-functions`** are internal libraries sourced by the helpers and services, not commands. Running one directly prints a description of what it is for.

Backup directory names under ``/backups`` are converted to archive names by replacing characters outside ``[a-zA-Z0-9_-]`` with underscores. If two directories would produce the same archive name (for example ``a.b`` and ``a_b``), the backup fails with an error before contacting the PBS server, rather than risking one directory silently overwriting the other in the snapshot. Rename one directory to resolve this. Directory names containing spaces are supported.

## FAQ

### Webhook notifications

Set `WEBHOOK_URL` to POST a notification after each backup, mirroring the email toggles: failures by default, successes only with `WEBHOOK_ON_SUCCESS=1`. Without a template the payload is a JSON object with `status`, `hostname`, `datastore`, `namespace`, `timestamp`, `duration_seconds` and `message` fields. With `WEBHOOK_TEMPLATE` those fields are available as `{status}`, `{hostname}`, `{datastore}`, `{namespace}`, `{timestamp}`, `{duration_seconds}` and `{message}` placeholders, which covers common endpoints:

* **ntfy**: `WEBHOOK_URL=https://ntfy.sh/your-topic` with `WEBHOOK_TEMPLATE={message}` (plain text).
* **Gotify**: `WEBHOOK_URL=https://gotify.example.com/message` with `WEBHOOK_AUTH_HEADER=X-Gotify-Key: <token>`, `WEBHOOK_CONTENT_TYPE=application/json` and `WEBHOOK_TEMPLATE={"title":"PBS backup {status}","message":"{message}"}`.
* **Slack**: `WEBHOOK_CONTENT_TYPE=application/json` with `WEBHOOK_TEMPLATE={"text":"{message}"}`.
* **Discord**: `WEBHOOK_CONTENT_TYPE=application/json` with `WEBHOOK_TEMPLATE={"content":"{message}"}`.
* **Telegram**: use a bot API `sendMessage` URL with a JSON template containing `chat_id` and `text`.

The URL and auth header are never logged and are passed to curl via its config file, not the command line. One attempt is made with a `WEBHOOK_TIMEOUT_SECONDS` timeout and no retries; a webhook failure is logged as a warning and never changes the backup outcome or blocks the other notifications. Run `test-notification` inside the container to verify the setup without a backup.

### I'm using the central Healthchecks.io instance and checks are not working

If you use the central Healthchecks.io instance you must the ``.env`` variable ``HEALTHCHECKS_SELF_HOSTED=false`` or checks will not work due to the additional URL subdirectory (``/ping``) used by self hosted instances.

### Error: Function not implemented (os error 38)

It appears that some Synology NAS platforms are missing support for the ``getrandom`` system call used during key creation which will block the container from starting. 

To bypass this issue you can manually create some keys or run the container on another platform to generate keys with a random password then transfer these (``encryption-key.json``  ``master-private.pem``  ``master-public.pem``) to the Synology docker container's ``/root/.config/proxmox-backup/`` bind mount.

See also:
- https://github.com/Aterfax/pbs-client-docker/issues/8
- https://forum.proxmox.com/threads/backup-client-encryption-not-working-inside-docker-container.139054/

> [!WARNING]  
> It is possible, but highly discouraged for you to bypass this issue by taking unencrypted backups. You can do this by setting `UNENCRYPTED=1` in your ``.env`` file and this will bypass the automatic key generation process.
>
>**This is a bad idea** as the backed-up data will be stored in plaintext. This means that the owner of the PBS backup server you are backing up to will have full access to explore the backed-up content.
<br><br>

### The PBS client is skipping mount points when doing backups

This is caused by the default behaviour of the PBS client to not traverse mountpoints and your choice in backup directory targets, e.g. mounting a folder in a subdirectory within ``/backup/myfolder``, e.g. ``/backup/myfolder/folder_to_backup`` rather than a directory within ``/backup/`` as ``/backup/folder_to_backup``.

You can either:

* Mount your folder targets within ``/backup/`` only.
* Use the ``PBS_BACKUP_CMD_APPEND_EXTRA_OPTS`` environment variable to set ``--include-dev`` arguments as per documentation here: https://pbs.proxmox.com/docs/backup-client.html#creating-backups
<br><br>

### My backup directory regularly changes name due to snapshotting

You can likely address this using a custom ``pre.d`` script which runs inside the container to update a symlink immediately prior to the backup. You can create a script and supply it with the ``$PRE_HOOK_DIR`` mechanism / directories.

e.g.

```bash
#!/usr/bin/env bash
# Finds the most recently modified subdirectory inside /mounts/myfolder
# and updates a symlink at /backup/myfolder-latest pointing to it.

SRC_DIR="/mounts/myfolder"
SYMLINK_DIR="/backups"

# Determine the "latest" subdirectory
latest_dir=$(find "$SRC_DIR" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%T@ %p\n' | sort -nr | head -n1 | awk '{print $2}')

# Exit silently if no subdirectories found
[ -n "$latest_dir" ] || exit 0

# Construct the symlink path: /backup/<basename-of-source>-latest
symlink_path="$SYMLINK_DIR/$(basename "$SRC_DIR")-latest"

# Update symlink
ln -sfn "$latest_dir" "$symlink_path"
```


### How can I exclude a subdirectory within one of my backup folders?

If we have a structure as below when mounted in the container:

```
/backup/myfolder/folder_to_backup
/backup/myfolder/folder_to_ignore
```

You would be able to exclude the second path in your docker compose file by mounting an empty Docker volume over the top of that path (rendering it empty inside the docker container) as below:

```
volumes:
  - /my_host_path/:/backup/myfolder/:ro
  - /backup/myfolder/folder_to_ignore # This mounts an empty Docker volume over the top of this path.
```  
<br>

## Troubleshooting

If you encounter issues, check the [Troubleshooting section](TROUBLESHOOTING.md)  for solutions to common problems.

If this section is lacking steps to resolve your issue please take a look in the Github discussions to see if someone else has already resolved your issue or 
please start a thread.

If you have a problem or feature request and you know this related directly to the code implemented by this repo please file an issue detailing the nature of the problem or feature and any steps for implementation within a pull request.

## Contributing

If you'd like to contribute to this project, follow these steps:

* Fork the repository.
* Create a new branch for your feature: git checkout -b feature-name.
* Make your changes and commit them e.g. : git commit -m "Add feature".
* Push to the branch: git push origin feature-name.
* Create a pull request explaining your changes.

## License

This project is licensed under the [GNU General Public License v3 (GPL-3)](https://www.tldrlegal.com/license/gnu-general-public-license-v3-gpl-3).

In short: You may copy, distribute and modify the software as long as you track changes/dates in source files. Any modifications to or software including (via compiler) GPL-licensed code must also be made available under the GPL along with build & install instructions.




