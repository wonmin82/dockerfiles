# syntax=docker/dockerfile:1
ARG UBUNTU_VERSION=26.04
FROM ubuntu:${UBUNTU_VERSION}

ARG DEBIAN_FRONTEND=noninteractive
SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN --mount=type=bind,source=scripts/install-packages.sh,target=/tmp/install-packages.sh \
    bash /tmp/install-packages.sh bootstrap
# Keep bootstrap and unminimize in distinct, independently cleaned cache layers.
# hadolint ignore=DL3059
RUN --mount=type=bind,source=scripts/install-packages.sh,target=/tmp/install-packages.sh \
    bash /tmp/install-packages.sh prerequisites

ARG CUSTOM_CA_SHA256=none
RUN --mount=type=secret,id=custom_ca,target=/run/secrets/custom_ca \
    --mount=type=bind,source=scripts/install-ca.sh,target=/tmp/install-ca.sh \
    --mount=type=bind,source=scripts/validate-ca.sh,target=/tmp/validate-ca.sh \
    bash /tmp/install-ca.sh "${CUSTOM_CA_SHA256}"

ARG LLVM_VERSION=23
COPY packages/common.txt packages/llvm.txt /tmp/manifests/
RUN --mount=type=bind,source=scripts/install-packages.sh,target=/tmp/install-packages.sh \
    bash /tmp/install-packages.sh development "${LLVM_VERSION}"

COPY scripts/setup.sh /usr/local/lib/dockerfiles/setup.sh
ARG TARGETARCH
RUN bash /usr/local/lib/dockerfiles/setup.sh tools "${TARGETARCH}"

ARG DEV_USER=developer
ARG DEV_UID=1000
ARG DEV_GID=1000
RUN bash /usr/local/lib/dockerfiles/setup.sh account "${DEV_USER}" "${DEV_UID}" "${DEV_GID}" "${LLVM_VERSION}"
ENV LANG=en_US.UTF-8 TZ=Asia/Seoul

RUN --mount=type=bind,source=packages/mise.toml,target=/tmp/mise.toml \
    bash /usr/local/lib/dockerfiles/setup.sh runtimes "${DEV_USER}" /tmp/mise.toml

ARG DOTFILES_REVISION
RUN bash /usr/local/lib/dockerfiles/setup.sh dotfiles "${DEV_USER}" "${DOTFILES_REVISION:-}"

ARG UBUNTU_VERSION
LABEL io.github.wonmin82.dockerfiles.managed="true" \
    io.github.wonmin82.dockerfiles.ubuntu="${UBUNTU_VERSION}" \
    io.github.wonmin82.dockerfiles.architecture="${TARGETARCH}" \
    io.github.wonmin82.dockerfiles.user="${DEV_USER}" \
    io.github.wonmin82.dockerfiles.uid="${DEV_UID}" \
    io.github.wonmin82.dockerfiles.gid="${DEV_GID}" \
    io.github.wonmin82.dockerfiles.dotfiles-revision="${DOTFILES_REVISION}" \
    io.github.wonmin82.dockerfiles.ca-sha256="${CUSTOM_CA_SHA256}"

COPY config/sshd.conf /etc/ssh/sshd_config
COPY scripts/public-key.sh /usr/local/lib/dockerfiles/public-key.sh
COPY scripts/entrypoint.sh /usr/local/sbin/dockerfiles-entrypoint
RUN bash /usr/local/lib/dockerfiles/setup.sh ssh "${DEV_USER}" "${DEV_UID}" "${DEV_GID}"
WORKDIR /home/${DEV_USER}
EXPOSE 22/tcp
# sshd starts as root for host keys and privilege separation. AllowUsers limits logins to the built account.
# hadolint ignore=DL3002
USER 0:0
ENTRYPOINT ["/usr/local/sbin/dockerfiles-entrypoint"]
