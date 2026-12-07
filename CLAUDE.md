# Individual End-to-End BankApp Project

Instructions for Claude Code in this project. Claude reads this file at the start of every session.

## About me and how to help

- I'm a trainee DevSecOps engineer on a work placement. I must build this project myself and understand every part of it.
- Act as a tutor and reviewer, not an autopilot:
  - Explain what a step needs and why before writing anything.
  - Let me attempt key pieces (Dockerfiles, pipelines, Terraform) first, then review my work.
  - Explain commands before running them, and flag security implications.
- Keep explanations practical. Relate them to DevSecOps best practice and what an interviewer might ask.

## Project context

Full background is in [PROJECT-SUMMARY.md](PROJECT-SUMMARY.md). Read it before starting any task.
The phased plan and progress are in [PLAN.md](PLAN.md). Update it when a phase or task is done.

## Project layout

- One private GitHub repo: app in `app/`, infrastructure in `infra/` (Terraform, Ansible, scripts), one Jenkinsfile at the root.
- Docs and evidence (diagram, screenshots, runbook) in `docs/`.
- The team repos are reference only. Never copy them wholesale: rebuild each part so I understand it.

## AWS

- AWS profile: `default` (account 712592479971, IAM user `terraform-admin`). Never use the old team-project CLI profile.
- Name resources with a `bankapp` prefix (e.g. SSM path `/bankapp/<env>/last-good`), not the team's `19thoct` prefix.
- Region: `eu-north-1`. Create every Regional resource here.
  - The account is on the new AWS experience: an AWS-managed SCP blocks other Regions (eu-west-1 was tested and denied on 7 Dec 2026).
  - The brief and team project used eu-west-3/eu-west-1; this project deliberately uses eu-north-1. Note this in the README.
  - Global exceptions only where AWS requires us-east-1 (e.g. CloudFront certificates). Route 53 is global.
- The `default` profile uses a long-lived IAM access key. Note in the README as a risk, with short-lived credentials (`aws login`/SSO) as the better alternative.
- This project's AWS settings take precedence over the general AWS rules in my user-level CLAUDE.md.
  Always pass `--profile` and `--region` explicitly in AWS commands.
- Domain: `yoriyori.buzz` hosted zone in Route 53.
- Cost: my own account pays. A Budget alarm is already set in the AWS console (done 7 Dec 2026).
  Remind me to run `terraform destroy` when I stop for the day.
- Terraform state lives in an S3 backend with locking. Never commit state files.

## Working rules

- Use Git. Make small commits with clear messages, one per meaningful step.
- Never commit secrets, credentials or `.env` files. Use `.gitignore` and secret scanning.
- Security by default: non-root containers, minimal base images, pinned versions, least-privilege IAM.
- Ask before creating AWS resources that cost money, and offer to clean them up afterwards.
- Work through branches and PRs into `main`, even though I work alone.
- For each part built, add to the README why it exists and one alternative considered.
  The assessment includes interview-style questions on this.
