variable "repository_name" {
  type = string
}

variable "keep_images" {
  description = "How many images to keep (older ones are deleted)"
  type        = number
  default     = 3
}
