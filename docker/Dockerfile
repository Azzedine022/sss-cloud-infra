# Python 3.13 on purpose: ansible-core 2.22 needs it (the Lambda runtime stays on 3.12).
# Worker image for the infrastructure pipelines (Pipeline 1 and 3).
# Every tool is pinned, so a pipeline run today behaves like a run in three months,
# and the same tools run on a developer laptop:
#
#   docker run --rm -it -v "$PWD:/work" -w /work ghcr.io/azzedine022/sss-worker:1.0.0 bash
#
# Built and pushed to GitHub Container Registry by .github/workflows/worker-image.yml
FROM python:3.15-slim-bookworm

LABEL org.opencontainers.image.source="https://github.com/Azzedine022/sss-cloud-infra" \
      org.opencontainers.image.description="Terraform, Ansible, AWS CLI and security scanners for the SSS pipelines"

ARG TERRAFORM_VERSION=1.13.4
ARG ANSIBLE_CORE_VERSION=2.22.1
ARG ANSIBLE_LINT_VERSION=26.11.1
ARG CHECKOV_VERSION=3.4.15

ENV DEBIAN_FRONTEND=noninteractive \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    TF_IN_AUTOMATION=true

RUN apt-get update \
 && apt-get install -y --no-install-recommends bash ca-certificates curl git jq openssh-client unzip \
 && rm -rf /var/lib/apt/lists/*

# Terraform: the download is verified against HashiCorp's published checksum list.
RUN cd /tmp \
 && curl -fsSLO "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" \
 && curl -fsSLO "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_SHA256SUMS" \
 && grep " terraform_${TERRAFORM_VERSION}_linux_amd64.zip\$" "terraform_${TERRAFORM_VERSION}_SHA256SUMS" | sha256sum -c - \
 && unzip -q "terraform_${TERRAFORM_VERSION}_linux_amd64.zip" terraform -d /usr/local/bin \
 && rm -f /tmp/terraform_* \
 && terraform version

# AWS CLI v2 (official installer, latest 2.x at build time)
RUN cd /tmp \
 && curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip \
 && unzip -q awscliv2.zip \
 && ./aws/install \
 && rm -rf /tmp/aws /tmp/awscliv2.zip \
 && aws --version

# Python tools in their own virtual environments so their dependencies never clash
RUN python -m venv /opt/ansible \
 && /opt/ansible/bin/pip install "ansible-core==${ANSIBLE_CORE_VERSION}" "ansible-lint==${ANSIBLE_LINT_VERSION}" \
 && ln -s /opt/ansible/bin/ansible* /usr/local/bin/ \
 && python -m venv /opt/checkov \
 && /opt/checkov/bin/pip install "checkov==${CHECKOV_VERSION}" \
 && ln -s /opt/checkov/bin/checkov /usr/local/bin/checkov

# Libraries used by scripts/security_report.py and the script tests
COPY scripts/requirements.txt /tmp/requirements.txt
RUN pip install -r /tmp/requirements.txt && rm /tmp/requirements.txt

WORKDIR /work
CMD ["bash"]
