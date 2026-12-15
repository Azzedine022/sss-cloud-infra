# Bootstrap (run once per AWS account)

Creates what the main Terraform needs before it can run:

| Resource | Why |
| --- | --- |
| S3 bucket `<project>-tfstate-<account>-<region>` | Remote Terraform state (versioned, encrypted, private, TLS only) |
| IAM OIDC provider for GitHub Actions | Pipelines log in to AWS without stored access keys |
| Role `<project>-gha-infra` | Pipeline 1, only from `main` / environment `production` of the infra repo |
| Role `<project>-gha-app` | Pipeline 2, can only update app code (releases bucket, Lambda code, instance refresh) |
| Role `<project>-gha-drift` | Pipeline 3, read-only plus publishing the report |
| AWS Budget | Emails at 50 %, 80 %, 100 % of the monthly budget |

## Steps (AWS CloudShell, region eu-north-1, logged in with the account you will keep using)

```bash
# 1. Get the code
git clone https://github.com/<github_owner>/sss-cloud-infra.git
cd sss-cloud-infra/bootstrap

# 2. Install Terraform (once; stays in ~/bin)
bash install-terraform-cloudshell.sh
source ~/.bashrc

# 3. Fill in your values
cp terraform.tfvars.example terraform.tfvars
nano terraform.tfvars

# 4. Create everything
terraform init
terraform apply

# 5. Show the values to copy into GitHub
terraform output github_repository_variables
```

Then confirm the AWS Budgets email subscription if one arrives.

The bootstrap keeps its own state locally in CloudShell (`terraform.tfstate`).
CloudShell keeps `$HOME` for 120 days of inactivity; back the file up if you want to
change the bootstrap later. Nothing secret is stored in it.
