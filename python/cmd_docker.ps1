# 🌟 プロジェクト名と設定を一括管理
$GCP_PROJECT_ID = "あなたのGCPプロジェクトID"
$REGION = "asia-northeast1"
$REPO_NAME = "ocr-pipeline-repo"
$VERSION = "v1"

# レジストリURLの組み立て
$REGISTRY = "${REGION}-docker.pkg.dev/${GCP_PROJECT_ID}/${REPO_NAME}"

Write-Host "zzzzz-" -ForegroundColor Cyan
docker build -t "${REGISTRY}/python-worker:${VERSION}" .

#
docker push "${REGISTRY}/python-worker:${VERSION}"

Write-Host "処理が完了しました！" -ForegroundColor Green
