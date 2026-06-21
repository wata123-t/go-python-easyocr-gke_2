##########################################################
# 0. ネットワーク定義（★今回追加の変更点）
##########################################################
# 専用のVPCネットワークを作成
resource "google_compute_network" "ocr_vpc" {
  name                    = "ocr-pipeline-vpc"
  auto_create_subnetworks = false # 自動で全リージョンにサブネットを作らない
}

# GKEを配置するための専用サブネットを作成
resource "google_compute_subnetwork" "ocr_subnet" {
  name                     = "ocr-pipeline-subnet"
  ip_cidr_range            = "10.0.0.0/24" # 10.0.0.1 〜 10.0.0.254
  region                   = var.region
  network                  = google_compute_network.ocr_vpc.id
  private_ip_google_access = true # Google API（GCSやPub/Sub）へのプライベート接続を許可

  secondary_ip_range {
    range_name    = "pod-ranges"
    ip_cidr_range = "192.168.16.0/20"
  }
  secondary_ip_range {
    range_name    = "services-ranges"
    ip_cidr_range = "192.168.32.0/20"
  }

}

# GKEノードがインターネットからコンテナを引っ張ったり、
# 外部と通信できるようにするためのNATゲートウェイ（ルーター）
resource "google_compute_router" "ocr_router" {
  name    = "ocr-pipeline-router"
  region  = var.region
  network = google_compute_network.ocr_vpc.id
}

resource "google_compute_router_nat" "ocr_nat" {
  name                               = "ocr-pipeline-nat"
  router                             = google_compute_router.ocr_router.name
  region                             = google_compute_router.ocr_router.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}


##########################################################
# 1. プロバイダー & 共通データ定義
##########################################################
provider "google" {
  project = var.project_id
  region  = var.region
}

data "google_client_config" "default" {}

provider "kubernetes" {
  host                   = "https://${google_container_cluster.primary.endpoint}"
  token                  = data.google_client_config.default.access_token
#  cluster_ca_certificate = base64decode(google_container_cluster.primary.master_auth[0].cluster_ca_certificate)

  cluster_ca_certificate = base64decode(
    google_container_cluster.primary.master_auth[0].cluster_ca_certificate
  )

}


# GKEノードプールが使用するデフォルトのコンピュートサービスアカウント
data "google_compute_default_service_account" "default" {}

##########################################################
# 2. クラウドストレージ (GCS バケット)
##########################################################
# 画像保存用バケット
resource "google_storage_bucket" "ocr_images" {
  name                     = "ocr-images-bucket-${var.project_id}"
  location                 = "ASIA-NORTHEAST1"
  force_destroy            = true
  public_access_prevention = "enforced"
}

# 処理結果（テキスト）保存用バケット
resource "google_storage_bucket" "ocr_results" {
  name                     = "ocr-results-bucket-${var.project_id}"
  location                 = "ASIA-NORTHEAST1"
  force_destroy            = true
  public_access_prevention = "enforced"
}

##########################################################
# 3. メッセージング (Pub/Sub)
##########################################################
resource "google_pubsub_topic" "ocr_task" {
  name = "ocr-task-topic"
}

resource "google_pubsub_subscription" "ocr_task_sub" {
  name                 = "ocr-task-sub"
  topic                = google_pubsub_topic.ocr_task.name
  ack_deadline_seconds = 60
}

##########################################################
# 4. コンテナレジストリ (Artifact Registry)
##########################################################
resource "google_artifact_registry_repository" "ocr_repo" {
  location      = var.region
  repository_id = "ocr-pipeline-repo"
  format        = "DOCKER"
}

# ==============================================================================
# 5. GKE クラスター（🌟Autopilotモードへ完全移行）
# ==============================================================================
resource "google_container_cluster" "primary" {
  name     = "ocr-pipeline-cluster"
  location = var.region # 🌟Autopilotは高可用性を担保するため「リージョン」指定になります

  deletion_protection = false

  # 🌟【最重要】Autopilotモードを有効化（ノードプール定義は丸ごと削除可能になります）
  enable_autopilot = true

  # カスタムVPCとサブネットを指定
  network    = google_compute_network.ocr_vpc.id
  subnetwork = google_compute_subnetwork.ocr_subnet.id

  # 非公開（プライベート）クラスター構成
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false # 外部（手元のPC）からkubectl操作を行えるようにする
  }

  # 🌟Autopilotでは、以下の ip_allocation_policy や workload_identity_config の記述は
  # Google側で自動で有効化・最適化されるため、記述自体を省略できます。
}

# ==============================================================================
# 5.5 GKE カスタムノードプール(Autopilot化に伴い削除)
# ==============================================================================

# ==============================================================================
# 6. IAM (サービスアカウントとGCP権限の定義)
# ==============================================================================

# --- 6-1. KEDA専用サービスアカウント（変更なし） ---
resource "google_service_account" "keda_sa" {
  account_id   = "keda-metrics-scaler"
  display_name = "KEDA Metrics Scaler Service Account"
}

resource "google_project_iam_member" "keda_pubsub_viewer" {
  project = var.project_id
  role    = "roles/pubsub.viewer"
  member  = "serviceAccount:${google_service_account.keda_sa.email}"
}

resource "google_project_iam_member" "keda_pubsub_subscriber" {
  project = var.project_id
  role    = "roles/pubsub.subscriber"
  member  = "serviceAccount:${google_service_account.keda_sa.email}"
}

resource "google_project_iam_member" "keda_monitoring_viewer" {
  project = var.project_id
  role    = "roles/monitoring.viewer"
  member  = "serviceAccount:${google_service_account.keda_sa.email}"
}

# --- 6-2. アプリケーション専用サービスアカウント（変更なし） ---
resource "google_service_account" "app_sa" {
  account_id   = "ocr-app-worker"
  display_name = "OCR Application App Worker Service Account"
}

resource "google_project_iam_member" "app_pubsub_publisher" {
  project = var.project_id
  role    = "roles/pubsub.publisher"
  member  = "serviceAccount:${google_service_account.app_sa.email}"
}

resource "google_project_iam_member" "app_storage_admin" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.app_sa.email}"
}

resource "google_project_iam_member" "app_pubsub_subscriber" {
  project = var.project_id
  role    = "roles/pubsub.subscriber"
  member  = "serviceAccount:${google_service_account.app_sa.email}"
}

# ------------------------------------------------------------------------------
# 🌟 Workload Identity User (GKEの世界とGCPの世界の紐付け)
# ------------------------------------------------------------------------------

# ① KEDA用の紐付け1:作業者（kedaネームスペースの「keda-operator」という名前のK8sアカウントと結合）
resource "google_service_account_iam_member" "keda_wi" {
  service_account_id = google_service_account.keda_sa.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[keda/keda-operator]"
  
  # 🌟【追記】GKEクラスターとノードプールが完全に出来上がってから作らせる
  depends_on = [
    google_container_cluster.primary
  ]
  
}


# KEDA用の紐付け2:Metrics Server（集計係）用の Workload Identity 紐付け
resource "google_service_account_iam_member" "keda_metrics_server_wi" {
  service_account_id = google_service_account.keda_sa.name
  role               = "roles/iam.workloadIdentityUser"
  
  # 末尾のターゲットを [keda/keda-metrics-apiserver] に変更
  member             = "serviceAccount:${var.project_id}.svc.id.goog[keda/keda-metrics-apiserver]"
  
  depends_on = [
    google_container_cluster.primary
  ]
}


# ② アプリ用の紐付け（defaultネームスペースの「ocr-app-sa」という名前のK8sアカウントと結合）
resource "google_service_account_iam_member" "app_wi" {
  service_account_id = google_service_account.app_sa.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[default/ocr-app-sa]"
  
  # 🌟【追記】GKEクラスターとノードプールが完全に出来上がってから作らせる
  depends_on = [
    google_container_cluster.primary
  ]
  
}

# ==============================================================================
# 7. Kubernetes 内部設定 (Namespace & 🌟ServiceAccountの作成)
# ==============================================================================
# ※ 以前あった「google_service_account_key」と「kubernetes_secret」は跡形もなく消去しました！

resource "kubernetes_namespace" "keda" {
  metadata {
    name = "keda"
  }
  depends_on = [google_container_cluster.primary]
}

# 🌟【追加】defaultネームスペース側に、アプリが身分を証明するための会員証（ServiceAccount）を作成
resource "kubernetes_service_account" "app_k8s_sa" {
  metadata {
    name      = "ocr-app-sa"
    namespace = "default"
    annotations = {
      # この注釈（アノテーション）を入れることで、GCPのSAとガチッとリンクします
      "iam.gke.io/gcp-service-account" = google_service_account.app_sa.email
    }
  }
  depends_on = [google_container_cluster.primary]
}


# ==============================================================================
# 8. クラウドロギングから BigQuery へのログ転送（シンク設定）
# ==============================================================================

# ログを蓄積するための BigQuery データセットを作成
resource "google_bigquery_dataset" "logging_dataset" {
  dataset_id                  = var.dataset_id
  friendly_name               = "GKE OCR Pipeline Logs"
  description                 = "Go と Python から出力されるカスタムログの蓄積用データセット"
  location                    = var.region
  delete_contents_on_destroy = true              # 試験環境用：terraform destroy時にテーブルも削除
}

# ログルーターシンクの定義（GKEの特定のログのみを抽出してBigQueryに送る）
resource "google_logging_project_sink" "bq_log_sink" {
  name        = "ocr-pipeline-log-sink"
  description = "GoとPythonコンテナの標準出力をBigQueryへ転送"
  destination = "bigquery.googleapis.com/projects/${var.project_id}/datasets/${var.dataset_id}"

  # フィルタ：GKE上の指定したコンテナ、またはログ内に特定のキー(RequestID)が含まれるものを対象にする
  # ※GoやPython側で `jsonPayload.RequestID` が出力されるため、これをフックします
  filter = <<EOT
    resource.type="k8s_container"
    jsonPayload.RequestID:*
  EOT

  # 一意のライター（サービスアカウント）を自動生成させて権限付与に利用する
  unique_writer_identity = true
}

# ログルーター（シンク）が BigQuery にデータを書き込めるように権限（IAM）を付与
resource "google_project_iam_member" "sink_bq_writer" {
  project = var.project_id
  role    = "roles/bigquery.dataEditor"
  member  = google_logging_project_sink.bq_log_sink.writer_identity
}

