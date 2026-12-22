#!/bin/bash
# Runs once at first boot (as root). Log: /var/log/cloud-init-output.log
set -euxo pipefail

curl -fsSL -o /etc/yum.repos.d/jenkins.repo https://pkg.jenkins.io/rpm-stable/jenkins.repo
dnf install -y fontconfig java-21-amazon-corretto jenkins
systemctl enable --now jenkins
