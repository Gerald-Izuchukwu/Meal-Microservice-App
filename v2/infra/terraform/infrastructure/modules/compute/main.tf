resource "aws_ecs_cluster" "meal-app-ecs-cluster" {
  name = "meal-app-ecs-cluster"
  setting {
    name  = "containerInsights"
    value = "enabled"
  }
  tags = {
    Name        = "meal-app-ecs-cluster"
    Environment = "Production"
  }
}

resource "aws_ecs_cluster_capacity_providers" "meal-app-ecs-capacity-provider" {
  cluster_name       = aws_ecs_cluster.meal-app-ecs-cluster.name
  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    base              = 1
    weight            = 1
    capacity_provider = "FARGATE"
  }

}

resource "aws_ecs_task_definition" "meal_app_auth_service_task" {
  family                   = "meal_app_auth_service_task"
  container_definitions    = file("${path.module}/json_data/auth.json")
  execution_role_arn       = var.ecs_task_execution_role_arn
  task_role_arn            = var.ecs_task_role_arn
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

}

resource "aws_ecs_task_definition" "meal_app_product_service_task" {
  family                   = "meal_app_product_service_task"
  container_definitions    = file("${path.module}/json_data/product.json")
  execution_role_arn       = var.ecs_task_execution_role_arn
  task_role_arn            = var.ecs_task_role_arn
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }
}

resource "aws_ecs_task_definition" "meal_app_delivery_service_task" {
  family                   = "meal_app_delivery_service_task"
  container_definitions    = file("${path.module}/json_data/delivery.json")
  execution_role_arn       = var.ecs_task_execution_role_arn
  task_role_arn            = var.ecs_task_role_arn
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }
}

resource "aws_ecs_task_definition" "meal_app_order_service_task" {
  family                   = "meal_app_order_service_task"
  container_definitions    = file("${path.module}/json_data/order.json")
  execution_role_arn       = var.ecs_task_execution_role_arn
  task_role_arn            = var.ecs_task_role_arn
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }
}

resource "aws_service_discovery_private_dns_namespace" "mealapp" {
  name = "mealapp.local"

  vpc = var.vpc_id

  tags = {
    Name    = "mealapp.local private dns namespace"
    Project = "meal-app"
  }
}

resource "aws_service_discovery_service" "auth" {
  name = "auth"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.mealapp.id

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {}
}

resource "aws_service_discovery_service" "product" {
  name = "product"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.mealapp.id

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {
  }
}

resource "aws_service_discovery_service" "order" {
  name = "order"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.mealapp.id

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {}
}

resource "aws_service_discovery_service" "delivery" {
  name = "delivery"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.mealapp.id

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {
  }
}

resource "aws_ecs_service" "user_auth" {
  name            = "user-auth"
  cluster         = aws_ecs_cluster.meal-app-ecs-cluster.id
  task_definition = aws_ecs_task_definition.meal_app_auth_service_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # The ALB health check needs time while the container starts and connects to DocumentDB.
  health_check_grace_period_seconds = 60

  load_balancer {
    target_group_arn = var.target_group_arns["auth"]
    container_name   = "meal-app_auth-service"
    container_port   = 9602
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.auth_sg_id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.auth.arn
  }
}

resource "aws_ecs_service" "product" {
  name            = "product"
  cluster         = aws_ecs_cluster.meal-app-ecs-cluster.id
  task_definition = aws_ecs_task_definition.meal_app_product_service_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # The ALB health check needs time while the container starts and connects to DocumentDB.
  health_check_grace_period_seconds = 60

  load_balancer {
    target_group_arn = var.target_group_arns["product"]
    container_name   = "meal-app_product-service"
    container_port   = 9601
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.product_sg_id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.product.arn
  }
}

resource "aws_ecs_service" "order" {
  name            = "order"
  cluster         = aws_ecs_cluster.meal-app-ecs-cluster.id
  task_definition = aws_ecs_task_definition.meal_app_order_service_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.order_sg_id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.order.arn
  }
}

resource "aws_ecs_service" "delivery" {
  name            = "delivery"
  cluster         = aws_ecs_cluster.meal-app-ecs-cluster.id
  task_definition = aws_ecs_task_definition.meal_app_delivery_service_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # The ALB health check needs time while the container starts and connects to DocumentDB.
  health_check_grace_period_seconds = 60

  load_balancer {
    target_group_arn = var.target_group_arns["delivery"]
    container_name   = "meal-app_delivery-service"
    container_port   = 9603
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.delivery_sg_id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.delivery.arn
  }
}

resource "aws_ecs_task_definition" "meal_app_ui_service_task" {
  family = "meal_app_ui_service_task"
  container_definitions = templatefile("${path.module}/json_data/ui.json.tftpl", {
    cognito_client_id = var.cognito_client_id
  })
  execution_role_arn       = var.ecs_task_execution_role_arn
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }
}

resource "aws_service_discovery_service" "ui" {
  name = "ui"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.mealapp.id

    dns_records {
      ttl  = 10
      type = "A"
    }
  }

  health_check_custom_config {}
}

resource "aws_ecs_service" "ui" {
  name            = "ui"
  cluster         = aws_ecs_cluster.meal-app-ecs-cluster.id
  task_definition = aws_ecs_task_definition.meal_app_ui_service_task.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  # The ALB health check needs time while the container starts and connects to DocumentDB.
  health_check_grace_period_seconds = 60

  load_balancer {
    target_group_arn = var.target_group_arns["ui"]
    container_name   = "meal-app_ui"
    container_port   = 80
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.ui_sg_id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn = aws_service_discovery_service.ui.arn
  }
}
