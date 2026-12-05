variable "log_groups" {
  type = map(string)
  default = {
    auth     = "/ecs/meal-app/auth-service"
    product  = "/ecs/meal-app/product-service"
    order    = "/ecs/meal-app/order-service"
    delivery = "/ecs/meal-app/delivery-service"
    ui       = "/ecs/meal-app/ui-service"
  }
}