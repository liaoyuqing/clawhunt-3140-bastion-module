#!/bin/bash
# Simulation entrypoint: configures sshd like a managed bastion host and
# applies the requested control mode. Every behavior is deterministic so the
# test scripts can prove both the positive and the negative control.
set -e

: "${ADMIN_CIDR:=192.0.2.0/24}"
: "${FIREWALL_MODE:=enforce}"
: "${MFA_ENABLED:=1}"
: "${SFTP_READONLY:=1}"
: "${AUDIT_ENABLED:=1}"

export MFA_ENABLED SFTP_READONLY AUDIT_ENABLED
mkdir -p /etc/bastion
printf '%s' "$AUDIT_ENABLED" > /etc/bastion/audit_enabled
chmod 0644 /etc/bastion/audit_enabled

ssh-keygen -A >/dev/null 2>&1 || true
mkdir -p /run/sshd /var/log/bastion
chmod 0777 /var/log/bastion

# Enroll a TOTP token for opsadmin; opsnomfa stays without any token.
if [ "$MFA_ENABLED" = "1" ] && [ ! -s /home/opsadmin/.google_authenticator ]; then
  su -s /bin/bash opsadmin -c "google-authenticator -t -d -f -C -q -r 3 -R 30 -w 3 -s /home/opsadmin/.google_authenticator" >/dev/null 2>&1 || true
  chown opsadmin:opsadmin /home/opsadmin/.google_authenticator 2>/dev/null || true
  chmod 600 /home/opsadmin/.google_authenticator 2>/dev/null || true
fi

cat > /etc/ssh/sshd_config <<EOF
Port 60022
PermitRootLogin no
UsePAM yes
X11Forwarding no
AllowTcpForwarding yes
Subsystem sftp internal-sftp
HostKey /etc/ssh/ssh_host_ed25519_key
HostKey /etc/ssh/ssh_host_rsa_key
PidFile /run/sshd.pid
EOF

if [ "$MFA_ENABLED" = "1" ]; then
  cat >> /etc/ssh/sshd_config <<EOF
PasswordAuthentication no
KbdInteractiveAuthentication yes
AuthenticationMethods keyboard-interactive
EOF
  if ! grep -q pam_google_authenticator /etc/pam.d/sshd; then
    sed -i "/^@include common-auth/a auth required pam_google_authenticator.so" /etc/pam.d/sshd
  fi
else
  cat >> /etc/ssh/sshd_config <<EOF
PasswordAuthentication yes
KbdInteractiveAuthentication no
EOF
  sed -i "/pam_google_authenticator/d" /etc/pam.d/sshd
fi

if [ "$SFTP_READONLY" = "1" ]; then
  cat >> /etc/ssh/sshd_config <<EOF
Match User opsreadonly
  ForceCommand internal-sftp -R
EOF
else
  cat >> /etc/ssh/sshd_config <<EOF
Match User opsreadonly
  ForceCommand internal-sftp
EOF
fi

# Packet filter: model the security group ingress rule for the bastion port.
if [ "$FIREWALL_MODE" = "enforce" ]; then
  iptables -F INPUT
  iptables -A INPUT -i lo -j ACCEPT
  iptables -A INPUT -p tcp --dport 60022 -s "$ADMIN_CIDR" -j ACCEPT
  iptables -A INPUT -p tcp --dport 60022 -j DROP
  iptables -A INPUT -p tcp --dport 22 -j DROP
else
  iptables -F INPUT
  iptables -A INPUT -j ACCEPT
fi

echo "sim config: firewall=$FIREWALL_MODE admin_cidr=$ADMIN_CIDR mfa=$MFA_ENABLED sftp_readonly=$SFTP_READONLY audit=$AUDIT_ENABLED"
exec /usr/sbin/sshd -D -e