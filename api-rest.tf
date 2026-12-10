##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

# AWS API Gateway REST API VPC Link
data "aws_api_gateway_vpc_link" "vpc_link" {
  count = try(var.aws_configuration.vpc_link_name, var.aws_configuration.rest_vpc_link_name, "") != "" ? 1 : 0
  name  = try(var.aws_configuration.vpc_link_name, var.aws_configuration.rest_vpc_link_name, "")
}

#################################################################
# Deploy api only if deploy_stage_only is false                 #
#################################################################
resource "aws_api_gateway_rest_api" "this" {
  count                        = local.deploy_stage_only == false && (!local.is_http_api) ? 1 : 0
  name                         = var.apigw_definition.name
  description                  = format("API Gateway HTTP API for %s - Version: %s - Environment: %s,\n%s", var.apigw_definition.name, var.apigw_definition.version, var.environment, try(local.final_content.info.description, ""))
  disable_execute_api_endpoint = try(var.aws_configuration.disable_execute_api_endpoint, true)
  minimum_compression_size     = try(var.aws_configuration.minimum_compression_size, null)
  put_rest_api_mode            = local.config_endpoint_type == "PRIVATE" ? try(var.aws_configuration.put_rest_api_mode, "overwrite") : "overwrite"
  body                         = local.api_body
  fail_on_warnings             = try(var.aws_configuration.fail_on_warnings, true)
  endpoint_configuration {
    types            = [local.config_endpoint_type]
    vpc_endpoint_ids = try(var.aws_configuration.vpc_endpoint_ids, null)
  }
  tags = local.all_tags
}

resource "aws_api_gateway_deployment" "this" {
  count       = local.deploy_stage_only == false && (!local.is_http_api) ? 1 : 0
  rest_api_id = aws_api_gateway_rest_api.this[0].id
  description = "Deployment for ${var.apigw_definition.name} - ${var.environment} - Version: ${local.source_version} - Fingerprint: ${local.deployment_fingerprint}"
  triggers = {
    redeploy = local.deployment_fingerprint
  }
  lifecycle {
    create_before_destroy = true
    destroy               = false
  }
}

resource "aws_api_gateway_stage" "this" {
  count                 = local.deploy_stage_only == false && (!local.is_http_api) ? 1 : 0
  description           = "Stage for ${var.apigw_definition.name} - ${var.environment}"
  deployment_id         = aws_api_gateway_deployment.this[0].id
  rest_api_id           = aws_api_gateway_rest_api.this[0].id
  stage_name            = local.deploy_stage_name
  xray_tracing_enabled  = try(var.aws_configuration.xray_enabled, null)
  cache_cluster_enabled = try(var.aws_configuration.cache_cluster_enabled, null)
  cache_cluster_size    = try(var.aws_configuration.cache_cluster_size, null)
  variables = merge(
    length(data.aws_api_gateway_vpc_link.vpc_link) > 0 && try(var.aws_configuration.rest_vpc_link.use_variables, true) ? {
      vpc_link = data.aws_api_gateway_vpc_link.vpc_link[0].id
    } : {},
    length(data.aws_api_gateway_vpc_link.vpc_link) > 0 && try(var.aws_configuration.rest_vpc_link.use_variables, true) && try(var.aws_configuration.rest_vpc_link.server_name, "") != "" ? {
      url = var.aws_configuration.rest_vpc_link.server_name
    } : {},
    length(data.aws_apigatewayv2_vpc_link.vpc_link) > 0 && try(var.aws_configuration.http_vpc_link.use_variables, true) ? {
      vpc_link       = data.aws_apigatewayv2_vpc_link.vpc_link[0].id
      vpc_target_arn = data.aws_lb.vpc_link[0].arn
      url            = var.aws_configuration.http_vpc_link.server_name
    } : {},
    local.is_lambda ? {
      lambdaEndpoint = data.aws_lambda_function.lambda_function[0].invoke_arn
    } : {},
    {
      for item in try(var.apigw_definition.stage_variables, {}) :
      item.name => item.value
    },
    {
      for item in try(var.aws_configuration.stage_variables, {}) :
      item.name => item.value
    }
  )
  client_certificate_id = try(var.aws_configuration.client_certificate_id, null)

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.logging.arn
    format = jsonencode({
      "requestId"         = "$context.requestId"
      "extendedRequestId" = "$context.extendedRequestId"
      "ip"                = "$context.identity.sourceIp"
      "caller"            = "$context.identity.caller"
      "user"              = "$context.identity.user"
      "userAgent"         = "$context.identity.userAgent"
      "requestTime"       = "$context.requestTime"
      "httpMethod"        = "$context.httpMethod"
      "resourcePath"      = "$context.resourcePath"
      "status"            = "$context.status"
      "protocol"          = "$context.protocol"
      "stage"             = "$context.stage"
      "responseLength"    = "$context.responseLength"
      "error"             = "$context.error.message"
      "errorType"         = "$context.error.responseType"
      "errorValString"    = "$context.error.validationErrorString"
    })
  }
  tags = local.all_tags

  lifecycle {
    create_before_destroy = true
  }
}

# Logging is enabled at stage level, so we need to set method settings for the stage if deploy_stage_only is true
resource "aws_api_gateway_method_settings" "this" {
  count       = local.deploy_stage_only == false && (!local.is_http_api) ? 1 : 0
  rest_api_id = aws_api_gateway_rest_api.this[0].id
  stage_name  = aws_api_gateway_stage.this[0].stage_name
  method_path = "*/*"
  settings {
    logging_level                              = try(var.aws_configuration.settings.logging_level, "ERROR")
    metrics_enabled                            = try(var.aws_configuration.settings.metrics_enabled, null)
    data_trace_enabled                         = try(var.aws_configuration.settings.data_trace_enabled, null)
    throttling_burst_limit                     = try(var.aws_configuration.settings.throttling_burst_limit, null)
    throttling_rate_limit                      = try(var.aws_configuration.settings.throttling_rate_limit, null)
    caching_enabled                            = try(var.aws_configuration.settings.caching_enabled, null)
    cache_ttl_in_seconds                       = try(var.aws_configuration.settings.cache_ttl_in_seconds, null)
    cache_data_encrypted                       = try(var.aws_configuration.settings.cache_data_encrypted, null)
    require_authorization_for_cache_control    = try(var.aws_configuration.settings.require_authorization_for_cache_control, null)
    unauthorized_cache_control_header_strategy = try(var.aws_configuration.settings.unauthorized_cache_control_header_strategy, null)
  }
}

#################################################################
# Deploy only stage as deploy_stage_only is true                #
#################################################################
data "aws_api_gateway_rest_api" "staged" {
  count = local.deploy_stage_only == true && (!local.is_http_api) ? 1 : 0
  name  = var.apigw_definition.name
}

resource "aws_api_gateway_deployment" "staged" {
  count       = local.deploy_stage_only == true && (!local.is_http_api) ? 1 : 0
  rest_api_id = data.aws_api_gateway_rest_api.staged[0].id
  description = "Deployment for ${var.apigw_definition.name} - ${var.environment} - Fingerprint: ${local.sha1}"
  triggers = {
    redeploy = local.sha1
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "staged" {
  count                 = local.deploy_stage_only == true && (!local.is_http_api) ? 1 : 0
  description           = "Stage Only for ${var.apigw_definition.name} - ${var.environment}"
  deployment_id         = aws_api_gateway_deployment.staged[0].id
  rest_api_id           = data.aws_api_gateway_rest_api.staged[0].id
  stage_name            = local.deploy_stage_name
  cache_cluster_enabled = try(var.aws_configuration.cache_cluster_enabled, false)
  variables = merge(length(data.aws_api_gateway_vpc_link.vpc_link) > 0 ? {
    vpc_link = data.aws_api_gateway_vpc_link.vpc_link[0].id
    } : {},
    {
      for item in try(var.apigw_definition.stage_variables, {}) :
      item.name => item.value
    },
    {
      for item in try(var.aws_configuration.stage_variables, {}) :
      item.name => item.value
    }
  )
  client_certificate_id = try(var.aws_configuration.client_certificate_id, null)

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.logging.arn
    format = jsonencode({
      "requestId"         = "$context.requestId"
      "extendedRequestId" = "$context.extendedRequestId"
      "ip"                = "$context.identity.sourceIp"
      "caller"            = "$context.identity.caller"
      "user"              = "$context.identity.user"
      "userAgent"         = "$context.identity.userAgent"
      "requestTime"       = "$context.requestTime"
      "httpMethod"        = "$context.httpMethod"
      "resourcePath"      = "$context.resourcePath"
      "status"            = "$context.status"
      "protocol"          = "$context.protocol"
      "stage"             = "$context.stage"
      "responseLength"    = "$context.responseLength"
      "error"             = "$context.error.message"
      "errorType"         = "$context.error.responseType"
      "errorValString"    = "$context.error.validationErrorString"
    })
  }
  tags = local.all_tags

  lifecycle {
    create_before_destroy = true
  }
}

# Logs are only applied at stage level, so if we are deploying only stage, we need to apply method settings to it as well
resource "aws_api_gateway_method_settings" "staged" {
  count       = local.deploy_stage_only == true && (!local.is_http_api) ? 1 : 0
  rest_api_id = data.aws_api_gateway_rest_api.staged[0].id
  stage_name  = aws_api_gateway_stage.staged[0].stage_name
  method_path = "*/*"
  settings {
    logging_level                              = try(var.aws_configuration.settings.logging_level, "ERROR")
    metrics_enabled                            = try(var.aws_configuration.settings.metrics_enabled, null)
    data_trace_enabled                         = try(var.aws_configuration.settings.data_trace_enabled, null)
    throttling_burst_limit                     = try(var.aws_configuration.settings.throttling_burst_limit, null)
    throttling_rate_limit                      = try(var.aws_configuration.settings.throttling_rate_limit, null)
    caching_enabled                            = try(var.aws_configuration.settings.caching_enabled, null)
    cache_ttl_in_seconds                       = try(var.aws_configuration.settings.cache_ttl_in_seconds, null)
    cache_data_encrypted                       = try(var.aws_configuration.settings.cache_data_encrypted, null)
    require_authorization_for_cache_control    = try(var.aws_configuration.settings.require_authorization_for_cache_control, null)
    unauthorized_cache_control_header_strategy = try(var.aws_configuration.settings.unauthorized_cache_control_header_strategy, null)
  }
}

# WAF Web ACL lookup by name, only when no ARN is provided
data "aws_wafv2_web_acl" "waf" {
  count = try(var.aws_configuration.waf.enabled, false) && try(var.aws_configuration.waf.arn, "") == "" && !local.is_http_api ? 1 : 0
  name  = var.aws_configuration.waf.name
  scope = try(var.aws_configuration.waf.scope, "REGIONAL")
}

resource "aws_wafv2_web_acl_association" "waf" {
  count        = try(var.aws_configuration.waf.enabled, false) && !local.is_http_api ? 1 : 0
  web_acl_arn  = try(var.aws_configuration.waf.arn, "") != "" ? var.aws_configuration.waf.arn : data.aws_wafv2_web_acl.waf[0].arn
  resource_arn = local.deploy_stage_only == false ? aws_api_gateway_stage.this[0].arn : aws_api_gateway_stage.staged[0].arn
}