#
# Proxmox Backup Solution Client Dockerfile.
#
#
# Named stage so Dependabot's docker updater, which only reads FROM
# lines, proposes rclone pin bumps. Keep in sync in both Dockerfiles.
FROM rclone/rclone:1.76.1 AS rclone

FROM ghcr.io/linuxserver/baseimage-debian:trixie AS base

LABEL maintainer="Aterfax"

# Get initial required packages
# jq, curl and hostname are used by the helper scripts and healthchecks;
# install them explicitly rather than relying on the base image.
RUN apt-get update && apt-get install -y --no-install-recommends wget cron expect nullmailer bsd-mailx ca-certificates curl jq hostname && \
rm -rf /var/lib/apt/lists/*

# Get the Proxmox signing keys and add to trust store
RUN curl -fsSL -o /usr/share/keyrings/proxmox-archive-keyring.gpg https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg && \
printf 'Types: deb\nURIs: http://download.proxmox.com/debian/pbs-client\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/proxmox-archive-keyring.gpg\n' > /etc/apt/sources.list.d/pbs-client.sources

# Run updates, installs and clean up to minimise image size
RUN apt-get update && \
apt-get install -y --no-install-recommends proxmox-backup-client && \
apt-get autoclean -y && \
apt-get autoremove -y && \
rm -rf /var/lib/apt/lists/* && \
rm -rf /var/cache/apt/archives

# This is the mount point to put your volumes / bind mounts.
RUN mkdir /backups

#COPY ./src/s6-services/env-test /etc/s6-overlay/s6-rc.d/env-test
#RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/env-test

COPY ./src/expect_scripts/client_key /etc/s6-overlay/s6-rc.d/key_setup/client_key
COPY ./src/expect_scripts/client_master_key /etc/s6-overlay/s6-rc.d/key_setup/client_master_key
COPY ./src/s6-services/key_setup /etc/s6-overlay/s6-rc.d/key_setup
COPY ./src/s6-services/key_setup /etc/s6-overlay/s6-rc.d/key_setup
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/key_setup

COPY ./src/s6-services/setup_check /etc/s6-overlay/s6-rc.d/setup_check
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/setup_check

COPY ./src/s6-services/backup /etc/s6-overlay/s6-rc.d/backup
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/backup

COPY ./src/s6-services/cron-backup /etc/s6-overlay/s6-rc.d/cron-backup
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/cron-backup

COPY ./src/s6-services/nullmailer-configure /etc/s6-overlay/s6-rc.d/nullmailer-configure
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/nullmailer-configure

COPY ./src/s6-services/nullmailer-service /etc/s6-overlay/s6-rc.d/nullmailer-service
RUN touch etc/s6-overlay/s6-rc.d/user/contents.d/nullmailer-service

COPY ./src/helper_scripts/* /usr/local/sbin/
RUN chmod +x /usr/local/sbin/*

# The probe fails only when the container itself is broken
# (cron not running and no backup in progress). Cron starts
# after the start-up backup, which can run far longer than
# the start period, so the probe passes while that backup
# or a proxmox-backup-client process is running. A failed
# or stale backup is reported in the healthcheck output but
# does not mark the container unhealthy, so orchestrators
# do not restart it over a backup problem a restart cannot
# fix.
HEALTHCHECK --interval=1m --timeout=10s --start-period=2m --retries=3 \
    CMD ["/usr/local/sbin/healthcheck"]

COPY ./src/branding.txt /etc/s6-overlay/s6-rc.d/init-adduser/branding

# Highly experimental S3 FUSE variant. Published only under the
# *-experimental-s3 tag family; the standard image above (the default
# target, last stage) contains neither rclone nor fuse3. Build with
# --target experimental-s3. rclone is pinned; the multi-arch image
# resolves to the build platform.
FROM base AS experimental-s3
RUN apt-get update && apt-get install -y --no-install-recommends fuse3 && \
apt-get autoclean -y && \
rm -rf /var/lib/apt/lists/* && \
rm -rf /var/cache/apt/archives
COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
LABEL org.opencontainers.image.title="pbs-client (experimental S3 FUSE variant)"

# Standard image. Keep this stage last so a plain build with no
# --target produces the standard image.
FROM base AS standard
