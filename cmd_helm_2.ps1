# プロジェクト名をPowerShellの変数にセット
$GCP_PROJECT_ID = "あなたのGCPプロジェクトID"

# 🌟 アプリケーションデプロイ（プロジェクトIDを外部から注入）
helm install ocr-pipeline ./helm-chart `
  --set gcp.projectId="${GCP_PROJECT_ID}"
