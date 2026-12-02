variable "name_prefix" {
  type    = string
  default = "meal-app"
}

variable "queues" {
  type = map(object({
    visibility_timeout = number
    max_receive_count  = number
    retention_seconds  = number
  }))
  default = {
    USER     = { visibility_timeout = 30, max_receive_count = 20, retention_seconds = 86400 }
    PRODUCT  = { visibility_timeout = 60, max_receive_count = 5, retention_seconds = 345600 }
    ORDER    = { visibility_timeout = 60, max_receive_count = 5, retention_seconds = 345600 }
    DELIVERY = { visibility_timeout = 60, max_receive_count = 5, retention_seconds = 345600 }
  }
}