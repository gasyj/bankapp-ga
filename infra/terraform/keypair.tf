# -----------------------------------------------------------------------------
# BANKAPPGA-10: the EC2 key pair used to SSH to the bastion and, through it,
# to the servers. The key was generated locally with:
#   ssh-keygen -t ed25519 -f ~/.ssh/bankapp -C "bankapp"
# Terraform uploads only the PUBLIC key. The private key is never read here,
# so it never appears in the state file or the repository.
# (Not used: the tls_private_key resource, which would store the private key
#  in plain text in the state.)
# -----------------------------------------------------------------------------

resource "aws_key_pair" "main" {
  key_name   = "${var.project}-key"
  public_key = file(pathexpand(var.public_key_path)) # pathexpand turns ~ into your home folder

  tags = {
    Name = "${var.project}-key"
  }
}
