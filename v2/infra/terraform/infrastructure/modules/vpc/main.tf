resource "aws_vpc" "MealAppVpc" {

  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name        = "Meal App VPC"
    Environment = "Production"
  }

}

data "aws_availability_zones" "available" {
  region = var.aws_region
  state  = "available"
}

locals {
  selected_azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

resource "aws_subnet" "public" {
  count             = 2
  vpc_id            = aws_vpc.MealAppVpc.id
  cidr_block        = cidrsubnet(aws_vpc.MealAppVpc.cidr_block, 8, count.index)
  availability_zone = local.selected_azs[count.index]
  tags = {
    Name        = "Meal App Public Subnet ${count.index + 1}"
    Environment = "Production"
  }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.MealAppVpc.id
  cidr_block        = cidrsubnet(aws_vpc.MealAppVpc.cidr_block, 8, count.index + 2)
  availability_zone = local.selected_azs[count.index]
  tags = {
    Name        = "Meal App private Subnet ${count.index + 1}"
    Environment = "Production"
  }
}

resource "aws_subnet" "db_private" {
  count             = 2
  vpc_id            = aws_vpc.MealAppVpc.id
  cidr_block        = cidrsubnet(aws_vpc.MealAppVpc.cidr_block, 8, count.index + 4)
  availability_zone = local.selected_azs[count.index]
  tags = {
    Name        = "Meal App DB private Subnet ${count.index + 1}"
    Environment = "Production"
  }

}

resource "aws_internet_gateway" "MealAppInternetGateway" {
  vpc_id = aws_vpc.MealAppVpc.id

  tags = {
    Name        = "Meal App Internet Gateway"
    Environment = "Production"
  }
}

resource "aws_route_table" "MealAppRouteTable" {
  vpc_id = aws_vpc.MealAppVpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.MealAppInternetGateway.id
  }
}

resource "aws_route_table_association" "MealAppRouteTableAssociation" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.MealAppRouteTable.id
}

resource "aws_nat_gateway" "MealAppNatGateway" {
  allocation_id = aws_eip.MealAppEIP.id
  subnet_id     = aws_subnet.public[0].id

  depends_on = [aws_internet_gateway.MealAppInternetGateway]

  tags = {
    Name        = "Meal App NAT Gateway"
    Environment = "Production"
  }
}

resource "aws_eip" "MealAppEIP" {
  domain = "vpc"

  depends_on = [aws_internet_gateway.MealAppInternetGateway]

  tags = {
    Name        = "Meal App EIP"
    Environment = "Production"
  }
}

resource "aws_route_table" "MealAppPrivateRouteTable" {
  vpc_id = aws_vpc.MealAppVpc.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.MealAppNatGateway.id
  }
}

resource "aws_route_table_association" "MealAppPrivateRouteTableAssociation" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.MealAppPrivateRouteTable.id
}
