# Remote state settings (not secret). Change the bucket name for another account:
# it is the `state_bucket` output of the bootstrap.
bucket       = "sss-tfstate-113415263173-eu-north-1"
key          = "sss/terraform.tfstate"
region       = "eu-north-1"
use_lockfile = true
encrypt      = true
