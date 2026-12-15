# Changelog (infrastructure)

Every version bump gets a line here with the reason. The app repo has its own changelog and the two are linked by `requires_infra`.

| Version | Why |
|---|---|
| 1.0.0 | First complete infrastructure: VPC, ALB, CloudFront, WAF, Auto Scaling group, API Gateway, Lambda, S3, DynamoDB, monitoring. |
| 1.1.0 | The upload button calls the API from the browser, so the API now allows exactly one origin (CORS): preflight method, Lambda `ALLOWED_ORIGIN`, headers on API Gateway errors. |
| 1.1.1 | nginx blocked the browser's request to the API (Content-Security-Policy `connect-src`), so it now allows the API address. Also fixed the API redeploy trigger, which made the apply fail with "inconsistent final plan". |
