# sss-cloud-infra

Infrastructure of **Cloud for SSS**, a small file share on AWS (region `eu-north-1`), built
with **Terraform** and **Ansible** and delivered by **three GitHub Actions pipelines**.
The application code lives in the sister repository
[`sss-cloud-app`](https://github.com/Azzedine022/sss-cloud-app).

## What gets built

```
 users ──HTTPS──> CloudFront ──(secret header)──> Application Load Balancer ──> EC2 Auto Scaling group (2-4 servers, private subnets)
                  (free *.cloudfront.net cert)     (+ WAF)                       Nginx -> APP, configured by Ansible at boot
 clients ──HTTPS + API key──> API Gateway ──> Lambda ──> S3 (files) + DynamoDB (name, description)
```

* **API**: serverless. API Gateway with API key, usage plan and throttling, Lambda, S3, DynamoDB.
  The upload button on the web page calls it straight from the browser, so the API allows exactly one
  origin (the CloudFront address) through CORS: an `OPTIONS` preflight answered by API Gateway, the
  `ALLOWED_ORIGIN` setting of the Lambda, and CORS headers on API Gateway's own error responses.
  The API key is never stored in the page: the user types it into the upload dialog.
* **APP**: IaaS. Auto Scaling group (target tracking on CPU) behind an ALB; the servers sit in
  private subnets **without internet access** (no NAT gateway) and reach S3 and DynamoDB through
  free gateway endpoints. They configure themselves at boot with an Ansible playbook from S3.
* **Edge**: CloudFront gives HTTPS without owning a domain; the ALB only accepts CloudFront
  (managed prefix list plus a secret header) and has a WAF (rate limit, AWS managed rules).
* **Operations**: CloudWatch alarms to an SNS topic (e-mail optional via `alert_email`), CloudTrail, SSM parameters that publish
  versions and names to the pipelines, S3 buckets that are private, encrypted and versioned.

## Repository layout

```
terraform/      the environment (api.tf, app.tf, edge.tf, network.tf, monitoring.tf, ...)
ansible/        playbook and roles base, app, nginx (run on every server at first boot)
bootstrap/      one-time setup: state bucket, GitHub OIDC roles, budget (own local state)
app-src/        git submodule: the application repo, pinned to a version tag
docker/         Dockerfile of the worker image used by the pipelines
scripts/        helpers used by the pipelines: version check, drift check, security audit
security/       findings that were reviewed and accepted
tests/          tests of the helper scripts
.github/        Pipeline 1, Pipeline 3, worker image build
VERSION         infra version (semantic versioning)
```


