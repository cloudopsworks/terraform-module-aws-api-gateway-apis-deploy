##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#
# Authorizer rendering for REST and HTTP APIs. Plan-only: no cloud credentials are required.

mock_provider "aws" {
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:/aws/apigateway/test"
    }
  }
  mock_resource "aws_api_gateway_stage" {
    defaults = {
      arn           = "arn:aws:apigateway:us-east-1::/restapis/r1s2t3u4v5/stages/test"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:r1s2t3u4v5/test"
    }
  }
  mock_resource "aws_apigatewayv2_stage" {
    defaults = {
      arn           = "arn:aws:apigateway:us-east-1::/apis/a1b2c3d4e5/stages/test"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:a1b2c3d4e5/test"
    }
  }
  mock_data "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-east-1:123456789012:function:test"
      invoke_arn = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:123456789012:function:test/invocations"
    }
  }
  mock_data "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/test"
    }
  }
  mock_data "aws_cognito_user_pool" {
    defaults = {
      arn = "arn:aws:cognito-idp:us-east-1:123456789012:userpool/us-east-1_ABC123"
    }
  }
  mock_data "aws_wafv2_web_acl" {
    defaults = {
      arn = "arn:aws:wafv2:us-east-1:123456789012:regional/webacl/test/abcd"
    }
  }
  mock_data "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/app/test/abcd"
    }
  }
  mock_data "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/test/abcd/efgh"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "us-east-1"
    }
  }
  mock_data "aws_apigatewayv2_apis" {
    defaults = {
      ids = ["a1b2c3d4e5"]
    }
  }
  mock_data "aws_api_gateway_rest_api" {
    defaults = {
      id = "r1s2t3u4v5"
    }
  }
}

mock_provider "local" {}

variables {
  org = {
    organization_name = "acme"
    organization_unit = "payments"
    environment_type  = "nonprod"
    environment_name  = "dev"
  }
  environment   = "dev"
  absolute_path = "tests"
  api_files_dir = "apifiles"
  release = {
    name = "orders"
  }
  cloud_type = "lambda"
  apigw_definition = {
    name      = "secured"
    version   = "v1"
    file_name = "secured"
  }
}

run "rest_lambda_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = false
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "method.request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes["Lambda-Auth"]) == jsonencode({
      name                           = "Authorization"
      type                           = "apiKey"
      in                             = "header"
      "x-amazon-apigateway-authtype" = "custom"
      "x-amazon-apigateway-authorizer" = {
        authorizerUri                  = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:123456789012:function:test/invocations"
        identitySource                 = "method.request.header.Authorization"
        authorizerCredentials          = "arn:aws:iam::123456789012:role/test"
        authorizerResultTtlInSeconds   = 300
        authorizerPayloadFormatVersion = "2.0"
        enableSimpleResponses          = false
        type                           = "REQUEST"
      }
    })
    error_message = "Unexpected REST Lambda authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes)) == jsonencode(["Lambda-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 1
    error_message = "A Lambda authorizer needs an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 0
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "rest_jwt_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = false
      authorizers = [
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              {
                issuer    = "https://idp.example.com"
                audiences = ["orders-api"]
                additional_claims = [
                  { claim_name = "department", required = true, expected_values = ["eng"] },
                  { claim_name = "tenant" },
                ]
              },
              {
                issuer    = "https://partner.example.com/"
                audiences = ["partner-a", "partner-b"]
              },
            ]
            default_algorithms = ["RS256", "ES256"]
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes["JWT-Auth"]) == jsonencode({
      name                           = "Authorization"
      type                           = "apiKey"
      in                             = "header"
      "x-amazon-apigateway-authtype" = "jwt"
      "x-amazon-apigateway-authorizer" = {
        type = "jwt"
        jwtConfiguration = {
          issuers = [
            {
              issuer    = "https://idp.example.com"
              audiences = ["orders-api"]
              additionalClaims = [
                { claimName = "department", format = "SINGLE_STRING", required = true, expectedValues = ["eng"] },
                { claimName = "tenant", format = "SINGLE_STRING", required = false, expectedValues = [] },
              ]
            },
            {
              issuer           = "https://partner.example.com/"
              audiences        = ["partner-a", "partner-b"]
              additionalClaims = []
            },
          ]
          defaultAlgorithms = ["RS256", "ES256"]
        }
      }
    })
    error_message = "Unexpected REST JWT authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes)) == jsonencode(["JWT-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(data.aws_lambda_function.lambda_authorizer) == 0
    error_message = "Only Lambda authorizers may look up a function or create an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 0
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "rest_cognito_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = false
      authorizers = [
        {
          name     = "Cognito-Auth"
          authtype = "cognito"
          cognito = {
            user_pool_id = "us-east-1_ABC123"
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes["Cognito-Auth"]) == jsonencode({
      name                           = "Authorization"
      type                           = "apiKey"
      in                             = "header"
      "x-amazon-apigateway-authtype" = "cognito_user_pools"
      "x-amazon-apigateway-authorizer" = {
        type                         = "cognito_user_pools"
        providerARNs                 = ["arn:aws:cognito-idp:us-east-1:123456789012:userpool/us-east-1_ABC123"]
        identityValidationExpression = ""
      }
    })
    error_message = "Unexpected REST Cognito authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes)) == jsonencode(["Cognito-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(data.aws_lambda_function.lambda_authorizer) == 0
    error_message = "Only Lambda authorizers may look up a function or create an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 1
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "rest_mixed_authorizers" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = false
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "method.request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              {
                issuer    = "https://idp.example.com"
                audiences = ["orders-api"]
                additional_claims = [
                  { claim_name = "department", required = true, expected_values = ["eng"] },
                  { claim_name = "tenant" },
                ]
              },
              {
                issuer    = "https://partner.example.com/"
                audiences = ["partner-a", "partner-b"]
              },
            ]
            default_algorithms = ["RS256", "ES256"]
          }
        },
        {
          name     = "Cognito-Auth"
          authtype = "cognito"
          cognito = {
            user_pool_id = "us-east-1_ABC123"
          }
        },
      ]
    }
  }

  assert {
    condition     = jsonencode(keys(jsondecode(aws_api_gateway_rest_api.this[0].body).components.securitySchemes)) == jsonencode(["Cognito-Auth", "JWT-Auth", "Lambda-Auth"])
    error_message = "All three authorizer types must be rendered together."
  }
  assert {
    condition     = jsonencode(jsondecode(aws_api_gateway_rest_api.this[0].body).paths["/jwt"].get.security) == jsonencode([{ "JWT-Auth" = ["orders:read"] }])
    error_message = "Operation security blocks and scopes must survive enrichment."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 1
    error_message = "A Lambda authorizer needs an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 1
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "rest_stage_only_lambda_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage      = "dev"
      http_api   = false
      stage_only = true
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "method.request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
      ]
    }
  }

  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(aws_lambda_permission.staged) == 1
    error_message = "Stage-only deployments must scope the authorizer permission to the staged stage."
  }
}

run "http_lambda_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "$request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes["Lambda-Auth"]) == jsonencode({
      name                           = "Authorization"
      type                           = "apiKey"
      in                             = "header"
      "x-amazon-apigateway-authtype" = "custom"
      "x-amazon-apigateway-authorizer" = {
        authorizerUri                  = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:123456789012:function:test/invocations"
        identitySource                 = "$request.header.Authorization"
        authorizerCredentials          = "arn:aws:iam::123456789012:role/test"
        authorizerResultTtlInSeconds   = 300
        authorizerPayloadFormatVersion = "2.0"
        enableSimpleResponses          = false
        type                           = "REQUEST"
      }
    })
    error_message = "Unexpected HTTP Lambda authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes)) == jsonencode(["Lambda-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 1
    error_message = "A Lambda authorizer needs an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 0
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "http_jwt_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              { issuer = "https://idp.example.com", audiences = ["orders-api", "orders-web"] },
            ]
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes["JWT-Auth"]) == jsonencode({
      type = "oauth2"
      "x-amazon-apigateway-authorizer" = {
        type           = "jwt"
        identitySource = "$request.header.Authorization"
        jwtConfiguration = {
          issuer   = "https://idp.example.com"
          audience = ["orders-api", "orders-web"]
        }
      }
    })
    error_message = "Unexpected HTTP JWT authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes)) == jsonencode(["JWT-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(data.aws_lambda_function.lambda_authorizer) == 0
    error_message = "Only Lambda authorizers may look up a function or create an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 0
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "http_cognito_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name     = "Cognito-Auth"
          authtype = "cognito"
          cognito = {
            user_pool_id = "us-east-1_ABC123"
            client_ids   = ["client-a", "client-b"]
          }
        },
      ]
    }
  }

  assert {
    condition = jsonencode(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes["Cognito-Auth"]) == jsonencode({
      type = "oauth2"
      "x-amazon-apigateway-authorizer" = {
        type           = "jwt"
        identitySource = "$request.header.Authorization"
        jwtConfiguration = {
          issuer   = "https://cognito-idp.us-east-1.amazonaws.com/us-east-1_ABC123"
          audience = ["client-a", "client-b"]
        }
      }
    })
    error_message = "Unexpected HTTP Cognito authorizer scheme."
  }
  assert {
    condition     = jsonencode(keys(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes)) == jsonencode(["Cognito-Auth"])
    error_message = "Only the declared authorizer may be rendered."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(data.aws_lambda_function.lambda_authorizer) == 0
    error_message = "Only Lambda authorizers may look up a function or create an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 1
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "http_mixed_authorizers" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "$request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              { issuer = "https://idp.example.com", audiences = ["orders-api", "orders-web"] },
            ]
          }
        },
        {
          name     = "Cognito-Auth"
          authtype = "cognito"
          cognito = {
            user_pool_id = "us-east-1_ABC123"
            client_ids   = ["client-a", "client-b"]
          }
        },
      ]
    }
  }

  assert {
    condition     = jsonencode(keys(jsondecode(aws_apigatewayv2_api.this[0].body).components.securitySchemes)) == jsonencode(["Cognito-Auth", "JWT-Auth", "Lambda-Auth"])
    error_message = "All three authorizer types must be rendered together."
  }
  assert {
    condition     = jsonencode(jsondecode(aws_apigatewayv2_api.this[0].body).paths["/jwt"].get.security) == jsonencode([{ "JWT-Auth" = ["orders:read"] }])
    error_message = "Operation security blocks and scopes must survive enrichment."
  }
  assert {
    condition     = length(aws_lambda_permission.this) == 1
    error_message = "A Lambda authorizer needs an invoke permission."
  }
  assert {
    condition     = length(data.aws_cognito_user_pool.cognito_authorizer) == 1
    error_message = "Unexpected number of Cognito user pool lookups."
  }
}

run "http_stage_only_lambda_authorizer" {
  command = plan

  variables {
    aws_configuration = {
      stage      = "dev"
      http_api   = true
      stage_only = true
      authorizers = [
        {
          name               = "Lambda-Auth"
          authtype           = "lambda"
          type               = "request"
          identity_source    = "$request.header.Authorization"
          result_ttl_seconds = 300
          lambda = {
            function  = "auth-dev"
            exec_role = "auth-dev-exec-role"
          }
        },
      ]
    }
  }

  assert {
    condition     = length(aws_lambda_permission.this) == 0 && length(aws_lambda_permission.staged) == 1
    error_message = "Stage-only deployments must scope the authorizer permission to the staged stage."
  }
}

run "http_jwt_rejects_multiple_issuers" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              {
                issuer    = "https://idp.example.com"
                audiences = ["orders-api"]
              },
              {
                issuer    = "https://partner.example.com/"
                audiences = ["partner-a", "partner-b"]
              },
            ]
            default_algorithms = ["RS256", "ES256"]
          }
        },
      ]
    }
  }

  expect_failures = [aws_apigatewayv2_api.this]
}

run "http_jwt_rejects_additional_claims" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name     = "JWT-Auth"
          authtype = "jwt"
          jwt = {
            issuers = [
              { issuer = "https://idp.example.com", audiences = ["orders-api", "orders-web"], additional_claims = [{ claim_name = "department" }] },
            ]
          }
        },
      ]
    }
  }

  expect_failures = [aws_apigatewayv2_api.this]
}

run "http_cognito_requires_client_ids" {
  command = plan

  variables {
    aws_configuration = {
      stage    = "dev"
      http_api = true
      authorizers = [
        {
          name     = "Cognito-Auth"
          authtype = "cognito"
          cognito = {
            user_pool_id = "us-east-1_ABC123"
          }
        },
      ]
    }
  }

  expect_failures = [aws_apigatewayv2_api.this]
}
