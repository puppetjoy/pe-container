ARG BASE_IMAGE=almalinux:9
ARG COMPILER_IMAGE_VERSION=dev

FROM ${BASE_IMAGE}

ARG COMPILER_IMAGE_VERSION

RUN dnf install -y systemd epel-release procps-ng iproute cronie glibc-langpack-en \
        openssh-clients ca-certificates hostname shadow-utils && \
    dnf clean all

RUN mkdir -p /puppet/scripts/lib /puppet/state /puppet/compiler /var/log/puppetlabs && \
    printf 'COMPILER_IMAGE_VERSION=%s\nBUILD_TIMESTAMP=%s\n' \
        "${COMPILER_IMAGE_VERSION}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > /puppet/state/.build-metadata

COPY container/scripts/lib/state.sh /puppet/scripts/lib/state.sh
COPY container/scripts/lib/logging.sh /puppet/scripts/lib/logging.sh
COPY container/compiler/scripts/entrypoint.sh /puppet/compiler-entrypoint.sh
COPY container/compiler/scripts/bootstrap-compiler.sh /puppet/bootstrap-compiler.sh
COPY container/compiler/scripts/healthcheck.sh /puppet/healthcheck-compiler.sh
COPY container/compiler/scripts/reset-runtime-state.sh /puppet/reset-compiler-runtime-state.sh
COPY container/compiler/puppet /puppet/compiler/puppet
COPY container/compiler/systemd/pe-compiler-bootstrap.service /etc/systemd/system/pe-compiler-bootstrap.service

RUN chmod +x /puppet/compiler-entrypoint.sh /puppet/bootstrap-compiler.sh \
             /puppet/healthcheck-compiler.sh /puppet/reset-compiler-runtime-state.sh && \
    chmod -R a+rX /puppet/compiler/puppet && \
    chmod 0644 /etc/systemd/system/pe-compiler-bootstrap.service && \
    systemctl enable pe-compiler-bootstrap.service

ENV PATH=/opt/puppetlabs/bin:${PATH}
ENV PE_STATE_DIR=/puppet/state
ENV COMPILER_STATE_DIR=/puppet/state/compiler
ENV COMPILER_BOOTSTRAP_DIR=/puppet/compiler
ENV COMPILER_IMAGE_VERSION=${COMPILER_IMAGE_VERSION}
ENV LANG=en_US.UTF-8
ENV LC_ALL=en_US.UTF-8
ENV container=docker

STOPSIGNAL SIGRTMIN+3
VOLUME ["/sys/fs/cgroup"]
CMD ["/usr/sbin/init"]

HEALTHCHECK --interval=30s --timeout=10s --start-period=5s --retries=3 \
  CMD /puppet/healthcheck-compiler.sh
