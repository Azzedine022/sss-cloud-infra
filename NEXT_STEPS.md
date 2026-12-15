# Cloud for SSS - status and next steps (15 Dec 2026)

## Done
- Design document, bootstrap, main Terraform + Ansible (applied, working end to end).
- Pipelines 1, 2, 3, worker image, READMEs (this commit).

## Do now (one time, about 20 minutes) - details in README.md "First-time setup"
1. Commit the lock file and push both repos (infra commit message must contain [skip ci]).
2. GitHub variables, secret REPO_READ_TOKEN, environment `production` in BOTH repos.
3. Actions > Worker image > Run workflow, then make the package public.
4. Actions > Pipeline 1 > Run workflow (first plan/apply, should be (almost) empty).
5. Actions > Pipeline 3 > Run workflow (first report by e-mail).
6. Test Pipeline 2: in the app repo set "version" in release.json to 1.0.1, commit, push, then
   `git tag app-v1.0.1 && git push origin app-v1.0.1` (tests, approval, deploy, rolling update).

## Cost
`terraform destroy` (in terraform/) when you stop working.
