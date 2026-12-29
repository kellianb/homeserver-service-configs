# Workspace template: Docker container with one project folder (/projects/<project>).
# Runs on the docker daemon in the LXC pve01-workspaces, all paths are paths in that LXC.
# Upload after changes: coder templates push homeserver -d coder/template

terraform {
  required_providers {
    coder = {
      source  = "coder/coder"
      version = "~> 2.5"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.0"
    }
  }
}

# Connection settings come from DOCKER_HOST and DOCKER_CERT_PATH in ../compose.yml
provider "docker" {}

data "coder_provisioner" "me" {}
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

# Fixed after creation, so that a workspace can not be switched to another project
data "coder_parameter" "project" {
  name         = "project"
  display_name = "Project"
  description  = "Folder in /projects, created if it does not exist. Leave empty to use the workspace name."
  type         = "string"
  default      = ""
  icon         = "/icon/folder.svg"
  mutable      = false

  # Single folder name only: no slashes, no leading dot. Must accept "", Coder validates the default on upload.
  validation {
    regex = "^([A-Za-z0-9][A-Za-z0-9._-]*)?$"
    error = "Use letters, digits, dots, dashes and underscores, starting with a letter or digit."
  }
}

locals {
  project_dir = "/projects/${coalesce(data.coder_parameter.project.value, data.coder_workspace.me.name)}"

  # LAN address of pve01-docker (Traefik)
  coder_ip = "192.168.178.204"

  labels = {
    "coder.owner"          = data.coder_workspace_owner.me.name
    "coder.owner_id"       = data.coder_workspace_owner.me.id
    "coder.workspace_id"   = data.coder_workspace.me.id
    "coder.workspace_name" = data.coder_workspace.me.name
  }
}

resource "coder_agent" "main" {
  arch = data.coder_provisioner.me.arch
  os   = "linux"
  dir  = local.project_dir

  startup_script = <<-EOT
    set -e

    # Prepare user home with default files on first start
    if [ ! -f ~/.init_done ]; then
      cp -rT /etc/skel ~
      touch ~/.init_done
    fi

    # Docker creates a missing project folder as root, hand new (empty) ones to the workspace user
    if [ "$(stat -c %u '${local.project_dir}')" = 0 ] && [ -z "$(ls -A '${local.project_dir}')" ]; then
      sudo chown "$(id -u):$(id -g)" '${local.project_dir}'
    fi
  EOT

  env = {
    GIT_AUTHOR_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL    = data.coder_workspace_owner.me.email
    GIT_COMMITTER_NAME  = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL = data.coder_workspace_owner.me.email
  }

  metadata {
    display_name = "CPU Usage"
    key          = "0_cpu_usage"
    script       = "coder stat cpu"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "RAM Usage"
    key          = "1_ram_usage"
    script       = "coder stat mem"
    interval     = 10
    timeout      = 1
  }

  metadata {
    display_name = "Project Disk"
    key          = "2_project_disk"
    script       = "coder stat disk --path ${local.project_dir}"
    interval     = 60
    timeout      = 1
  }
}

# VS Code in the browser
module "code-server" {
  count    = data.coder_workspace.me.start_count
  source   = "registry.coder.com/coder/code-server/coder"
  version  = "1.6.0"
  agent_id = coder_agent.main.id
  folder   = local.project_dir
}

# Home directory (dotfiles, shell history, IDE state), one per workspace. Deleted together with the workspace.
resource "docker_volume" "home" {
  name = "coder-${data.coder_workspace.me.id}-home"

  # Protect the volume from being recreated due to changes in attributes
  lifecycle {
    ignore_changes = all
  }

  dynamic "labels" {
    for_each = local.labels
    content {
      label = labels.key
      value = labels.value
    }
  }
}

resource "docker_container" "workspace" {
  count    = data.coder_workspace.me.start_count
  image    = "codercom/example-base:ubuntu"
  name     = "coder-${data.coder_workspace_owner.me.name}-${lower(data.coder_workspace.me.name)}"
  hostname = data.coder_workspace.me.name
  memory   = 8192 # MiB

  entrypoint = ["sh", "-c", coder_agent.main.init_script]
  env        = ["CODER_AGENT_TOKEN=${coder_agent.main.token}"]

  # Reach Coder directly over the LAN instead of going through Cloudflare
  host {
    host = "code.kellian.cloud"
    ip   = local.coder_ip
  }

  volumes {
    container_path = "/home/coder"
    volume_name    = docker_volume.home.name
  }

  # Bind mount, not deleted together with the workspace
  volumes {
    container_path = local.project_dir
    host_path      = local.project_dir
  }

  dynamic "labels" {
    for_each = local.labels
    content {
      label = labels.key
      value = labels.value
    }
  }
}
