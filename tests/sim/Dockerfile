FROM debian:12

ARG DEBIAN_MIRROR=deb.debian.org

RUN sed -i "s|deb.debian.org|${DEBIAN_MIRROR}|g; s|security.debian.org|${DEBIAN_MIRROR}|g" /etc/apt/sources.list.d/debian.sources \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      openssh-server libpam-google-authenticator iptables iproute2 procps \
      netcat-openbsd expect python3 sshpass ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY bastion-entrypoint.sh session-audit.sh auditctl totp.py expect_login.exp /usr/local/bin/

RUN chmod 0755 /usr/local/bin/bastion-entrypoint.sh /usr/local/bin/session-audit.sh /usr/local/bin/auditctl /usr/local/bin/totp.py /usr/local/bin/expect_login.exp \
 && mkdir -p /run/sshd /var/log/bastion \
 && useradd -m -s /bin/bash opsadmin \
 && useradd -m -s /bin/bash opsreadonly \
 && useradd -m -s /bin/bash opsnomfa \
 && printf 'opsadmin:admin-demo-pass\nopsreadonly:readonly-demo-pass\nopsnomfa:nomfa-demo-pass\n' | chpasswd \
 && usermod -s /usr/local/bin/session-audit.sh opsadmin

EXPOSE 60022
ENTRYPOINT ["/usr/local/bin/bastion-entrypoint.sh"]