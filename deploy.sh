#!/usr/bin/env bash
# deploy.sh — Deploy m-admin v3.html to S3 + CloudFront
# Usage: bash deploy.sh [aws-region]
# Requires: AWS CLI configured with appropriate permissions

set -euo pipefail

REGION="${1:-us-east-1}"
BUCKET="octrol-m-admin-$(date +%s)"
HTML_FILE="$(dirname "$0")/M admin/v3.html"

echo "=== Octrol m-admin Deployment ==="
echo "Region:  $REGION"
echo "Bucket:  $BUCKET"
echo "File:    $HTML_FILE"
echo ""

# ── 1. Create S3 bucket ──────────────────────────────────────────────────────
echo "[1/6] Creating S3 bucket..."
if [ "$REGION" = "us-east-1" ]; then
  aws s3api create-bucket \
    --bucket "$BUCKET" \
    --region "$REGION"
else
  aws s3api create-bucket \
    --bucket "$BUCKET" \
    --region "$REGION" \
    --create-bucket-configuration LocationConstraint="$REGION"
fi

# ── 2. Block all public access (CloudFront OAC will handle access) ───────────
echo "[2/6] Blocking public access..."
aws s3api put-public-access-block \
  --bucket "$BUCKET" \
  --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

# ── 3. Upload v3.html as index.html ─────────────────────────────────────────
echo "[3/6] Uploading v3.html..."
aws s3 cp "$HTML_FILE" "s3://$BUCKET/index.html" \
  --content-type "text/html" \
  --cache-control "no-cache, no-store, must-revalidate"

# ── 4. Create CloudFront Origin Access Control ───────────────────────────────
echo "[4/6] Creating CloudFront Origin Access Control..."
OAC_ID=$(aws cloudfront create-origin-access-control \
  --origin-access-control-config \
    "Name=octrol-m-admin-oac,Description=OAC for m-admin,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3" \
  --query 'OriginAccessControl.Id' \
  --output text)
echo "  OAC ID: $OAC_ID"

# ── 5. Create CloudFront distribution ───────────────────────────────────────
echo "[5/6] Creating CloudFront distribution (this takes ~5 minutes)..."
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
S3_DOMAIN="${BUCKET}.s3.${REGION}.amazonaws.com"

DIST_JSON=$(aws cloudfront create-distribution --distribution-config "{
  \"CallerReference\": \"octrol-m-admin-$(date +%s)\",
  \"Comment\": \"Octrol m-admin control plane\",
  \"DefaultRootObject\": \"index.html\",
  \"Origins\": {
    \"Quantity\": 1,
    \"Items\": [{
      \"Id\": \"s3-origin\",
      \"DomainName\": \"${S3_DOMAIN}\",
      \"OriginAccessControlId\": \"${OAC_ID}\",
      \"S3OriginConfig\": { \"OriginAccessIdentity\": \"\" }
    }]
  },
  \"DefaultCacheBehavior\": {
    \"TargetOriginId\": \"s3-origin\",
    \"ViewerProtocolPolicy\": \"redirect-to-https\",
    \"CachePolicyId\": \"658327ea-f89d-4fab-a63d-7e88639e58f6\",
    \"Compress\": true,
    \"AllowedMethods\": {
      \"Quantity\": 2,
      \"Items\": [\"GET\", \"HEAD\"]
    }
  },
  \"Enabled\": true,
  \"PriceClass\": \"PriceClass_100\",
  \"HttpVersion\": \"http2\"
}")

DIST_ID=$(echo "$DIST_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['Distribution']['Id'])")
DIST_DOMAIN=$(echo "$DIST_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['Distribution']['DomainName'])")
echo "  Distribution ID:  $DIST_ID"
echo "  Distribution URL: https://$DIST_DOMAIN"

# ── 6. Attach bucket policy allowing CloudFront OAC ─────────────────────────
echo "[6/6] Attaching S3 bucket policy for CloudFront OAC..."
aws s3api put-bucket-policy \
  --bucket "$BUCKET" \
  --policy "{
    \"Version\": \"2012-10-17\",
    \"Statement\": [{
      \"Sid\": \"AllowCloudFrontOAC\",
      \"Effect\": \"Allow\",
      \"Principal\": { \"Service\": \"cloudfront.amazonaws.com\" },
      \"Action\": \"s3:GetObject\",
      \"Resource\": \"arn:aws:s3:::${BUCKET}/*\",
      \"Condition\": {
        \"StringEquals\": {
          \"AWS:SourceArn\": \"arn:aws:cloudfront::${ACCOUNT_ID}:distribution/${DIST_ID}\"
        }
      }
    }]
  }"

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
echo "=== Deployment complete ==="
echo ""
echo "  S3 Bucket:   s3://$BUCKET"
echo "  URL:         https://$DIST_DOMAIN"
echo "  (CloudFront distribution typically takes 5-10 minutes to fully propagate)"
echo ""
echo "  To update the UI after changes, run:"
echo "  aws s3 cp 'M admin/v3.html' s3://$BUCKET/index.html --content-type text/html --cache-control 'no-cache'"
echo "  aws cloudfront create-invalidation --distribution-id $DIST_ID --paths '/*'"
echo ""
echo "  Once live, paste the URL above into the server URL field in the UI"
echo "  and configure it to point at your acf_live_server.py endpoint."
