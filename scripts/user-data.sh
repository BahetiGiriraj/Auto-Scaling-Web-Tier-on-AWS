#!/bin/bash
# EC2 user data for the Auto Scaling Group launch template.
# AMI: Amazon Linux 2023. Runs once, as root, at first boot of every instance.
#
# What it does:
#   1. Installs and starts nginx.
#   2. Reads the instance identity (ID, type, Availability Zone, private IP)
#      from the instance metadata service using IMDSv2 session tokens.
#   3. Writes a home page that shows that identity, so you can see which
#      instance answered a request that came through the load balancer.
#   4. Creates /health.html, the path the target group health check calls.
#   5. Validates the nginx configuration, restarts nginx, and checks the
#      health page locally.
#
# Output is written to /var/log/asg-nginx-user-data.log and to the system log.
# Paste this into: Launch templates > Advanced details > User data.
# The shebang must stay on the first line of the file.

set -euxo pipefail

exec > >(tee /var/log/asg-nginx-user-data.log | logger -t asg-nginx-user-data -s 2>/dev/console) 2>&1

dnf install -y nginx
systemctl enable --now nginx

IMDS="http://169.254.169.254/latest"

# IMDSv2: request a short-lived session token first, then send it with every call.
TOKEN=$(curl -sS --retry 5 --retry-delay 2 -X PUT "${IMDS}/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")

metadata() {
  curl -sS -H "X-aws-ec2-metadata-token: ${TOKEN}" "${IMDS}/meta-data/$1"
}

INSTANCE_ID=$(metadata instance-id)
INSTANCE_TYPE=$(metadata instance-type)
AZ=$(metadata placement/availability-zone)
PRIVATE_IP=$(metadata local-ipv4)

# The heredoc delimiter is unquoted on purpose, so the variables above are
# filled in when the file is written.
cat > /usr/share/nginx/html/index.html <<EOF
<!DOCTYPE html>
<html>
<head>
    <title>Auto Scaling Web Tier</title>
</head>
<body style="font-family:Arial;text-align:center;padding-top:50px">
    <h1>Auto Scaling Web Tier</h1>
    <h2>Application Load Balancer + Auto Scaling Group</h2>
    <p>Instance ID: ${INSTANCE_ID}</p>
    <p>Instance Type: ${INSTANCE_TYPE}</p>
    <p>Availability Zone: ${AZ}</p>
    <p>Private IP: ${PRIVATE_IP}</p>
    <p>Hostname: $(hostname)</p>
</body>
</html>
EOF

echo "healthy" > /usr/share/nginx/html/health.html

nginx -t
systemctl restart nginx
curl -fsS http://localhost/health.html