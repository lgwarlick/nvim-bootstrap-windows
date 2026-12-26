locals {
  a = "one"
    long_name="two"
}

output "sample" {
value = "${local.a} ${local.long_name}"
}
