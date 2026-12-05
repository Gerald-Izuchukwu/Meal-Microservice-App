variable "vpc_id" { type = string }
variable "private_subnet_ids" { type = list(string) }
variable "docdb_sg_id" { type = string }

variable "name_prefix" {
  type    = string
  default = "meal-app"
}

# SSM path where the auth service parameters live (created by the configs&secrets module)
variable "ssm_prefix" {
  type    = string
  default = "/meal-app/auth"
}

variable "docdb_port" {
  type    = number
  default = 27017
}
