##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

locals {
  deploy_stage_name          = var.aws_configuration.stage
  deploy_stage_only          = try(var.aws_configuration.stage_only, false)
  config_endpoint_type       = try(var.aws_configuration.endpoint_type, "REGIONAL")
  default_log_location       = try(var.aws_configuration.log_location, "/aws/apigateway")
  default_log_retention_days = try(var.aws_configuration.log_retention_days, 30)
  is_lambda                  = (var.cloud_type == "lambda")
  release_name               = try(var.release.name, "default")
  source_version             = try(var.release.source.version, "n/a")
  is_http_api                = try(var.aws_configuration.http_api, false)

  content_parameters = merge(
    {
      for k, v in data.aws_lambda_function.lambda_authorizer : k => {
        authorizer_uri         = v.invoke_arn
        authorizer_credentials = data.aws_iam_role.lambda_auth_exec_role[k].arn
      }
    },
    local.is_lambda ? {
      lambdaEndpoint            = data.aws_lambda_function.lambda_function[0].invoke_arn
      lambdaFunctionEndpoint    = data.aws_lambda_function.lambda_function[0].invoke_arn
      lambdaFunctionName        = data.aws_lambda_function.lambda_function[0].function_name
      lambdaFunctionExecRoleArn = data.aws_iam_role.lambda_function_exec_role[0].arn
      lambdaFunctionRoleArn     = data.aws_iam_role.lambda_function_exec_role[0].arn
    } : {},
    try(var.aws_configuration.http_vpc_link.type, "") == "lb" ? {
      elb = {
        server_name = var.aws_configuration.http_vpc_link.server_name
        endpoint    = data.aws_lb_listener.vpc_link[0].arn
        lb_arn      = data.aws_lb.vpc_link[0].arn
      }
    } : {},
    {
      for param in try(var.aws_configuration.custom_parameters, []) : param.name => param.value
    }
  )
  content = (fileexists("${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.json") ?
    jsondecode(templatefile("${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.json", local.content_parameters)) :
  yamldecode(templatefile("${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.yaml", local.content_parameters)))
  sha1 = filesha1(
    fileexists("${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.json") ?
    "${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.json" :
    "${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}.yaml"
  )

  # OpenAPI components: keep the spec's own components, inject the Lambda, JWT and Cognito
  # authorizers as securitySchemes and, for Lambda-backed HTTP APIs, the shared Lambda integration.
  components = merge(
    {
      for cname, cvalue in try(local.content.components, {}) : cname => cvalue
      if cname != "securitySchemes"
    },
    {
      "securitySchemes" = merge(
        {
          for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
            name                           = try(auth.scheme.name, "Authorization")
            type                           = try(auth.scheme.type, "apiKey")
            in                             = try(auth.scheme.in, "header")
            "x-amazon-apigateway-authtype" = try(auth.scheme.authtype, "custom")
            "x-amazon-apigateway-authorizer" = {
              authorizerUri                  = data.aws_lambda_function.lambda_authorizer[auth.name].invoke_arn
              identitySource                 = try(auth.identity_source, "$request.header.Authorization")
              authorizerCredentials          = data.aws_iam_role.lambda_auth_exec_role[auth.name].arn
              authorizerResultTtlInSeconds   = try(auth.result_ttl_seconds, 0)
              authorizerPayloadFormatVersion = try(auth.payload_format_version, "2.0")
              enableSimpleResponses          = try(auth.enable_simple_responses, false)
              type                           = upper(try(auth.type, "request"))
            }
          } if auth.authtype == "lambda"
        },
        {
          for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
            name                           = try(auth.scheme.name, "Authorization")
            type                           = try(auth.scheme.type, "apiKey")
            in                             = try(auth.scheme.in, "header")
            "x-amazon-apigateway-authtype" = "jwt"
            "x-amazon-apigateway-authorizer" = {
              type = "jwt"
              jwtConfiguration = {
                issuers = [
                  for issuer_conf in try(auth.jwt.issuers, []) : {
                    issuer    = issuer_conf.issuer
                    audiences = try(issuer_conf.audiences, issuer_conf.audience, [])
                    additionalClaims = [
                      for claim_conf in try(issuer_conf.additional_claims, []) : {
                        claimName      = claim_conf.claim_name
                        format         = try(claim_conf.format, "SINGLE_STRING")
                        required       = try(claim_conf.required, false)
                        expectedValues = try(claim_conf.expected_values, [])
                      }
                    ]
                  }
                ]
                defaultAlgorithms = try(auth.jwt.default_algorithms, ["RS256"])
              }
            }
          } if auth.authtype == "jwt" && !local.is_http_api
        },
        {
          for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
            name                           = try(auth.scheme.name, "Authorization")
            type                           = try(auth.scheme.type, "apiKey")
            in                             = try(auth.scheme.in, "header")
            "x-amazon-apigateway-authtype" = "cognito_user_pools"
            "x-amazon-apigateway-authorizer" = {
              type                         = "cognito_user_pools"
              providerARNs                 = [data.aws_cognito_user_pool.cognito_authorizer[auth.name].arn]
              identityValidationExpression = try(auth.cognito.identity_validation_expression, "")
            }
          } if auth.authtype == "cognito" && !local.is_http_api
        },
        # HTTP APIs accept a single issuer per JWT authorizer
        {
          for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
            type = "oauth2"
            "x-amazon-apigateway-authorizer" = {
              type           = "jwt"
              identitySource = try(auth.identity_source, "$request.header.Authorization")
              jwtConfiguration = {
                issuer   = try(auth.jwt.issuers[0].issuer, "")
                audience = try(auth.jwt.issuers[0].audiences, auth.jwt.issuers[0].audience, [])
              }
            }
          } if auth.authtype == "jwt" && local.is_http_api
        },
        # HTTP APIs have no Cognito authorizer type: use the user pool as JWT issuer.
        # User pool IDs are "<region>_<id>".
        {
          for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
            type = "oauth2"
            "x-amazon-apigateway-authorizer" = {
              type           = "jwt"
              identitySource = try(auth.identity_source, "$request.header.Authorization")
              jwtConfiguration = {
                issuer   = format("https://cognito-idp.%s.amazonaws.com/%s", split("_", auth.cognito.user_pool_id)[0], auth.cognito.user_pool_id)
                audience = try(auth.cognito.client_ids, [])
              }
            }
          } if auth.authtype == "cognito" && local.is_http_api
        }
      )
    },
    local.is_lambda && local.is_http_api ? {
      "x-amazon-apigateway-integrations" = {
        "lambda_integration" = {
          payloadFormatVersion = try(var.aws_configuration.lambda_options.format_version, "2.0")
          type                 = "aws_proxy"
          httpMethod           = try(var.aws_configuration.lambda_options.http_method, "POST")
          uri                  = data.aws_lambda_function.lambda_function[0].invoke_arn
          credentials          = data.aws_iam_role.lambda_function_exec_role[0].arn
          connectionType       = try(var.aws_configuration.lambda_options.connection_type, "INTERNET")
          responses            = try(var.aws_configuration.lambda_options.responses, {})
          passthroughBehavior  = try(var.aws_configuration.lambda_options.pass_through_behavior, "when_no_match")
          timeoutInMillis : try(var.aws_configuration.lambda_options.timeout_millis, 30000)
          contentHandling : try(var.aws_configuration.lambda_options.content_handling, "CONVERT_TO_TEXT")
        }
      }
    } : {}
  )

  # Path Item keys that are OpenAPI Operation objects; x-amazon-apigateway-integration
  # is valid only on these (parameters, summary, description, servers, $ref are skipped)
  apigw_operation_methods = ["get", "put", "post", "delete", "options", "head", "patch", "x-amazon-apigateway-any-method"]

  apis_gw_integrations = {
    for api_path, api in local.content["paths"] : api_path => {
      for method, method_def in api : method => {
        "x-amazon-apigateway-integration" = provider::deepmerge::mergo(
          try(method_def["x-amazon-apigateway-integration"], {}),
          local.is_lambda && local.is_http_api ? {
            "$ref" = "#/components/x-amazon-apigateway-integrations/lambda_integration"
          } : {},
          local.is_lambda && !local.is_http_api ? {
            "type"                = "aws_proxy"
            "httpMethod"          = try(var.aws_configuration.lambda_options.http_method, "POST")
            "uri"                 = data.aws_lambda_function.lambda_function[0].invoke_arn
            "credentials"         = data.aws_iam_role.lambda_function_exec_role[0].arn
            "connectionType"      = try(var.aws_configuration.lambda_options.connection_type, "INTERNET")
            "passthroughBehavior" = try(var.aws_configuration.lambda_options.pass_through_behavior, "when_no_match")
            "timeoutInMillis"     = try(var.aws_configuration.lambda_options.timeout_millis, 30000)
            "contentHandling"     = try(var.aws_configuration.lambda_options.content_handling, "CONVERT_TO_TEXT")
          } : {},
          !local.is_lambda && try(var.aws_configuration.http_vpc_link.type, "") == "lb" ? {
            uri                 = try(method_def["x-amazon-apigateway-integration"]["uri"], format("https://%s%s", (try(var.aws_configuration.http_vpc_link.use_variables, true) ? "$${stageVariables.url}" : var.aws_configuration.http_vpc_link.server_name), api_path))
            connectionId        = data.aws_apigatewayv2_vpc_link.vpc_link[0].id
            connectionType      = "VPC_LINK"
            integrationTarget   = data.aws_lb.vpc_link[0].arn
            passthroughBehavior = try(method_def["x-amazon-apigateway-integration"]["passthroughBehavior"], try(var.aws_configuration.http_vpc_link.pass_through_behavior, "when_no_templates"))
            httpMethod          = try(method_def["x-amazon-apigateway-integration"]["httpMethod"], startswith(method, "x-") ? "POST" : upper(method))
            type                = try(var.aws_configuration.http_vpc_link.integration_type, "http")
          } : {},
          !local.is_lambda && try(var.aws_configuration.rest_vpc_link.name, var.aws_configuration.rest_vpc_link_name, "") != "" ? {
            uri                 = try(method_def["x-amazon-apigateway-integration"]["uri"], format("https://%s%s", (try(var.aws_configuration.rest_vpc_link.use_variables, true) ? "$${stageVariables.url}" : var.aws_configuration.rest_vpc_link.server_name), api_path))
            connectionId        = try(var.aws_configuration.rest_vpc_link.use_variables, true) ? "$${stageVariables.vpc_link}" : data.aws_api_gateway_vpc_link.vpc_link[0].id
            connectionType      = "VPC_LINK"
            passthroughBehavior = try(method_def["x-amazon-apigateway-integration"]["passthroughBehavior"], try(var.aws_configuration.rest_vpc_link.pass_through_behavior, "when_no_templates"))
            type                = "http"
          } : {}
        )
      } if contains(local.apigw_operation_methods, lower(method))
    }
  }

  final_content = provider::deepmerge::mergo(local.content,
    {
      components = local.components
    },
    {
      paths = local.apis_gw_integrations
    }
  )

  api_body               = jsonencode(local.final_content)
  deployment_fingerprint = sha1(local.api_body)

  # Deployed stage, regardless of full-API or stage-only mode (null for the API type not in use)
  http_stage          = one(concat(aws_apigatewayv2_stage.this, aws_apigatewayv2_stage.staged))
  rest_stage          = one(concat(aws_api_gateway_stage.this, aws_api_gateway_stage.staged))
  stage_execution_arn = try(local.http_stage.execution_arn, local.rest_stage.execution_arn)
}

resource "local_file" "final_content_json" {
  count    = var.debug ? 1 : 0
  filename = "${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}_final.json"
  content  = jsonencode(local.final_content)
}

resource "local_file" "final_content_yaml" {
  count    = var.debug ? 1 : 0
  filename = "${var.absolute_path}/${var.api_files_dir}/${var.apigw_definition.file_name}_final.yaml"
  content  = yamlencode(local.final_content)
}

#################################################################
# Lambda Function call catalogue                                #
#################################################################
data "aws_lambda_function" "lambda_function" {
  count         = local.is_lambda ? 1 : 0
  function_name = format("%s-%s", local.release_name, var.environment)
}

data "aws_iam_role" "lambda_function_exec_role" {
  count = local.is_lambda ? 1 : 0
  name  = format("%s-%s-exec-role", local.release_name, var.environment)
}

resource "aws_lambda_permission" "lambda_function" {
  count               = local.is_lambda ? 1 : 0
  action              = "lambda:InvokeFunction"
  principal           = "apigateway.amazonaws.com"
  source_arn          = format("%s/*", local.stage_execution_arn)
  function_name       = data.aws_lambda_function.lambda_function[0].arn
  statement_id_prefix = format("apicall-%s", var.apigw_definition.name)
}

#################################################################
# Lambda authorizers catalogue                                  #
#################################################################
data "aws_lambda_function" "lambda_authorizer" {
  for_each = {
    for auth in try(var.aws_configuration.authorizers, []) :
    auth.name => auth
    if auth.authtype == "lambda"
  }
  function_name = each.value.lambda.function
}

# Cognito authorizers catalogue
data "aws_cognito_user_pool" "cognito_authorizer" {
  for_each = {
    for auth in try(var.aws_configuration.authorizers, []) :
    auth.name => auth
    if auth.authtype == "cognito"
  }
  user_pool_id = each.value.cognito.user_pool_id
}

data "aws_iam_role" "lambda_auth_exec_role" {
  for_each = {
    for auth in try(var.aws_configuration.authorizers, []) :
    auth.name => auth
    if auth.authtype == "lambda"
  }
  name = each.value.lambda.exec_role
}

data "aws_api_gateway_domain_name" "this" {
  count       = try(var.apigw_definition.domain_name, "") != "" ? 1 : 0
  domain_name = var.apigw_definition.domain_name
}

resource "aws_apigatewayv2_api_mapping" "this" {
  count           = local.deploy_stage_only == false && try(var.apigw_definition.domain_name, "") != "" ? 1 : 0
  api_id          = local.is_http_api ? aws_apigatewayv2_api.this[0].id : aws_api_gateway_rest_api.this[0].id
  stage           = local.is_http_api ? aws_apigatewayv2_stage.this[0].name : aws_api_gateway_stage.this[0].stage_name
  domain_name     = data.aws_api_gateway_domain_name.this[0].id
  api_mapping_key = var.apigw_definition.mapping
}

resource "aws_lambda_permission" "this" {
  for_each = {
    for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
      auth_name = auth.name
    } if auth.authtype == "lambda" && local.deploy_stage_only == false
  }
  action              = "lambda:InvokeFunction"
  principal           = "apigateway.amazonaws.com"
  source_arn          = local.is_http_api ? aws_apigatewayv2_stage.this[0].execution_arn : aws_api_gateway_stage.this[0].execution_arn
  function_name       = data.aws_lambda_function.lambda_authorizer[each.key].arn
  statement_id_prefix = format("%s-%s", each.key, var.apigw_definition.name)
}

resource "aws_lambda_permission" "staged" {
  for_each = {
    for auth in try(var.aws_configuration.authorizers, []) : auth.name => {
      auth_name = auth.name
    } if auth.authtype == "lambda" && local.deploy_stage_only == true
  }
  action              = "lambda:InvokeFunction"
  principal           = "apigateway.amazonaws.com"
  source_arn          = local.is_http_api ? aws_apigatewayv2_stage.staged[0].execution_arn : aws_api_gateway_stage.staged[0].execution_arn
  function_name       = data.aws_lambda_function.lambda_authorizer[each.key].arn
  statement_id_prefix = format("%s-%s", each.key, var.apigw_definition.name)
}
