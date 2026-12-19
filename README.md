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

After the initial setup, see [Making a code change](#making-a-code-change) for the full release steps.

## Versioning

Each Lambda has a semver `VERSION` file, which is stored on every report in DynamoDB (`orchestrator_version`, `processor_version`). Bump the version whenever you change a Lambda's `.py` files or `requirements.lock`:

- **Minor** for changes that could affect report content (prompts aside, which are versioned in S3)
- **Patch** for changes that can't (logging, refactors)
- **Major** for big rewrites

`cdk/lambda/versions.json` records the input hash (`.py` files + `requirements.lock`) of each released version, and `cdk synth`/`cdk deploy` check every Lambda against it. For a quick experiment, `STOCKBOT_SKIP_VERSION_CHECK=1 cdk deploy` skips the version checks and stamps the version as `X.Y.Z-unversioned`, so those reports can be filtered out.

## Making a code change

After changing a Lambda's `.py` files or `requirements.lock`:

```bash
# 1. Rebuild the zip
cdk/lambda/package_for_lambda.sh portfolio_processor

# 2. Bump the version (see Versioning for how to decide the number)
echo "1.1.0" > cdk/lambda/portfolio_processor/VERSION

# 3. Record the new version in versions.json
cd cdk && npm run update-versions

# 4. Commit VERSION and versions.json along with the code, then deploy
cdk deploy
```

Steps 1 and 2 can happen in either order, but step 3 must come after step 2.

If you skip a step, nothing ships mislabeled. Either a command refuses, or `cdk deploy` fails and says what to run:

| Skipped | What happens |
|---|---|
| Rebuild | `cdk deploy` fails: the zip wasn't built from the current code |
| Bump | `npm run update-versions` refuses and leaves `versions.json` unchanged |
| Record | `cdk deploy` fails: `VERSION` doesn't match `versions.json` |

Things to know:

- **Errors show up one at a time.** Synth stops at the first problem it finds, so after skipping several steps you may need a few rounds of fix-and-deploy.
- **A recorded version can't be re-recorded with different code.** If you change code after running `update-versions` but *before deploying*, restore `versions.json` (e.g. `git checkout -- cdk/lambda/versions.json`) and rerun `update-versions`. If that version was already deployed, bump again instead: reports already carry that version number, and re-recording it would give it two meanings.
- **Not checked:** whether you picked the right bump level, and whether `VERSION` and `versions.json` are committed. The deploy uses your working tree either way.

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
