# Terrapod's own configuration, as code. Source of truth for what lives *inside* Terrapod
# (VCS connection, variable sets, workspaces, roles). The deployment itself is ../terrapod.yaml.
#
# State lives in Terrapod, in workspace `terrapod-config` (local execution: plans run on your Mac,
# so file() can read the GitHub App key from sensitive/). A lab rebuild wipes it along with
# everything it describes, so `make terrapod-config` on a fresh lab simply creates it all again.
terraform {
  required_version = ">= 1.6"

  cloud {
    hostname     = "terrapod.localhost:8443"
    organization = "default"
    workspaces {
      name = "terrapod-config"
    }
  }

  required_providers {
    terrapod = {
      # Served by the instance itself (fetched from the project's GitHub releases on first use).
      source  = "terrapod.localhost:8443/default/terrapod"
      version = "~> 2.0"
    }
  }
}

# Token: TERRAPOD_TOKEN (the provider does NOT read `terraform login` credentials; `make
# terrapod-config` exports it from ~/.terraform.d/credentials.tfrc.json for you).
provider "terrapod" {
  hostname = "terrapod.localhost:8443"
}
