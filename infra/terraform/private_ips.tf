# -----------------------------------------------------------------------------
# Fixed private IPs for the tool servers (private subnet a).
# Jenkins needs SonarQube's address and SonarQube needs Jenkins' address.
# If each waited for the other's IP, Terraform would be stuck in a loop.
# Fixed IPs break the loop, and they stay the same after every rebuild.
# (.0 to .3 are reserved by AWS, so I start at .10)
# -----------------------------------------------------------------------------

locals {
  private_ips = {
    jenkins   = cidrhost(var.private_subnet_cidrs[0], 10) # 172.16.3.10
    sonarqube = cidrhost(var.private_subnet_cidrs[0], 11) # 172.16.3.11
    nexus     = cidrhost(var.private_subnet_cidrs[0], 12) # 172.16.3.12 (later)
  }
}
