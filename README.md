# StockBot

An AI agent that builds a hypothetical stock portfolio once a week and emails the report. Built on AWS with CDK (TypeScript) and Python Lambdas running the [Strands](https://strandsagents.com) agent SDK on Amazon Bedrock.

- **Invocation Lambda** (`cdk/lambda/invocation`): fetches the prompt from S3, runs the agent with Finnhub and Tavily tools, and hands the report to the processor.
- **Portfolio Processor Lambda** (`cdk/lambda/portfolio_processor`): parses the report, stores it in DynamoDB, and emails it via SNS.
- An EventBridge rule runs the Invocation Lambda every Monday at 02:00 UTC.

## Prerequisites

- An AWS account with credentials configured for the AWS CLI. Deploy to `us-east-1`, since the Lambdas read their secrets from that region.
- Access to the Claude model used in `cdk/lambda/invocation/agent.py` enabled in Amazon Bedrock
- Node.js (current LTS), plus the AWS CDK CLI: `npm install -g aws-cdk`
- Python 3 and `zip` to build the Lambda packages
- API keys for [Finnhub](https://finnhub.io) and [Tavily](https://tavily.com)

## Build

Each Lambda is packaged into `cdk/lambda/<function>/deployed_assets.zip` from its pinned `requirements.lock` and `.py` files:

```bash
cd cdk/lambda
./package_for_lambda.sh invocation
./package_for_lambda.sh portfolio_processor
```

Re-run these after changing a Lambda's code or dependencies. Then deploy.

## Deploy

```bash
cd cdk
npm ci                       # install the CDK app's pinned dependencies
cdk bootstrap                # once per AWS account/region
cdk deploy
```

## First-time setup

After the first deploy:

1. **Add the API keys** (the deploy creates the secrets with placeholder values):
   ```bash
   aws secretsmanager put-secret-value --secret-id FinnhubApiKey --secret-string "<finnhub-key>"
   aws secretsmanager put-secret-value --secret-id TavilyApiKey --secret-string "<tavily-key>"
   ```
2. **Upload the prompt** to the rules bucket as `prompt.txt`:
   ```bash
   BUCKET=$(aws lambda get-function-configuration --function-name StockbotInvocationLambda \
     --query Environment.Variables.RULES_BUCKET_NAME --output text)
   aws s3 cp prompt.txt "s3://$BUCKET/prompt.txt"
   ```
3. **Subscribe to the report emails**: in the SNS console, add an email subscription to the topic whose name contains `TradeAlertsTopic` and confirm it from your inbox.

## Run a report manually

```bash
aws lambda invoke --function-name StockbotInvocationLambda \
  --invocation-type Event --payload '{}' /dev/null
```

The report email arrives once the agent finishes, which can take several minutes. Logs are in CloudWatch under `/aws/lambda/StockbotInvocationLambda` and `/aws/lambda/StockBotPortfolioProcessorLambda`.
