# プロジェクト名をPowerShellの変数にセット
$GCP_PROJECT_ID = "あなたのGCPプロジェクトID"

# クラスター接続
gcloud container clusters get-credentials ocr-pipeline-cluster --region asia-northeast1



helm install keda kedacore/keda `
  --namespace keda `
  --set rbac.create=true `
  --set serviceAccount.operator.annotations."iam\.gke\.io/gcp-service-account"=keda-metrics-scaler@${GCP_PROJECT_ID}.iam.gserviceaccount.com `
  --set serviceAccount.metricServer.annotations."iam\.gke\.io/gcp-service-account"=keda-metrics-scaler@${GCP_PROJECT_ID}.iam.gserviceaccount.com

