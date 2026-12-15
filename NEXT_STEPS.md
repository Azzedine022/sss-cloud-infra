# Cloud for SSS — status and next steps (15 Dec 2026)

## Done
- Design document (AWS): https://claude.ai/artifact/Lx1wyf86hiZVXGLv8YMSgx
- Bootstrap applied in AWS (eu-north-1, account 113415263173, root user):
  state bucket `sss-tfstate-113415263173-eu-north-1`, GitHub OIDC provider,
  roles `sss-gha-infra`, `sss-gha-app`, `sss-gha-drift`, budget alert.
- `sss-cloud-app`: upload Lambda (api/), file browser APP (app/), 23 passing tests.
- `sss-cloud-infra`: Terraform (terraform/), Ansible playbook (ansible/, lint clean),
  bootstrap (bootstrap/). Terraform is NOT yet run: first real test is step 3.

## Next
1. On GitHub (user Azzedine022) create two empty PRIVATE repos:
   `sss-cloud-infra` and `sss-cloud-app`.
2. Push both folders (from CloudShell after uploading sss-project.zip):
   ```bash
   cd ~ && unzip -o sss-project.zip
   cd ~/sss-cloud-app && git init -b main && git add . && git commit -m "app v1.0.0"
   git remote add origin https://github.com/Azzedine022/sss-cloud-app.git && git push -u origin main
   git tag app-v1.0.0 && git push origin app-v1.0.0
   cd ~/sss-cloud-infra && git init -b main
   git submodule add https://github.com/Azzedine022/sss-cloud-app.git app-src
   (cd app-src && git checkout app-v1.0.0)
   git add . && git commit -m "infra v1.0.0" && git remote add origin https://github.com/Azzedine022/sss-cloud-infra.git
   git push -u origin main && git tag infra-v1.0.0 && git push origin infra-v1.0.0
   ```
   GitHub asks for a password: use a Personal Access Token (Settings > Developer settings > Tokens).
3. First deploy from CloudShell:
   ```bash
   cd ~/sss-cloud-infra/terraform
   cp terraform.tfvars.example terraform.tfvars
   sed -i 's/you@example.com/azzedine.Razzouki02@outlook.com/' terraform.tfvars
   terraform init -backend-config=backend.hcl
   terraform apply
   ```
   Paste any error to Claude. Confirm the SNS email. Then test:
   `terraform output upload_example` and open `terraform output app_url`.
4. COST: run `terraform destroy` when you stop working (keeps the $100 credit safe).

## Still to build (ask Claude to continue)
- Pipelines 1, 2, 3 (GitHub Actions) + Docker worker image
- READMEs for both repos, classroom50 push (extra remote `classroom`)
