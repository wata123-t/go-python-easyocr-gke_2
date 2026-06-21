# 🌟 プロジェクト名と設定を一括管理
$GCP_PROJECT_ID = "あなたのGCPプロジェクトID"
$REGION = "asia-northeast1"
$REPO_NAME = "ocr-pipeline-repo"
$VERSION = "v1"

# レジストリURLの組み立て
$REGISTRY = "${REGION}-docker.pkg.dev/${GCP_PROJECT_ID}/${REPO_NAME}"

Write-Host "--- ●1. 【go api】イメージのビルド & push ---" -ForegroundColor Cyan
docker build -t "${REGISTRY}/go-api:${VERSION}" .
docker push "${REGISTRY}/go-api:${VERSION}"
