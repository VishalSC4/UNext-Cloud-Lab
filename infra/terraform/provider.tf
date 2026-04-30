provider "aws" {
  region = var.aws_region
  # Credentials from: AWS_ACCESS_KEY_ID + AWS_SECRET_ACCESS_KEY env vars
  # OR ~/.aws/credentials  OR  EC2 instance profile
}
