import os
import time
import signal
import sys
import json  
import psutil  
import urllib.request
from google.cloud import storage
from google.cloud import pubsub_v1
import easyocr

# グローバルでクライアントを1度だけ初期化
PROJECT_ID = os.environ.get("GCP_PROJECT_ID")
SUBSCRIBER = pubsub_v1.SubscriberClient()
STORAGE_CLIENT = storage.Client()
POD_NAME = os.environ.get("POD_NAME", "local-python-pod")

# 🌟【コスト最適化】起動時に1度だけグローバルでEasyOCRモデルをメモリに展開（プレロード）
# AutopilotのCPU環境を想定し、明示的に gpu=False を指定して無駄な探索を省きます
print("[Python Worker] EasyOCRモデルを初期化中 (日本語/英語)...", flush=True)
READER = easyocr.Reader(['ja', 'en'], gpu=False)
print("[Python Worker] EasyOCRの準備が完了しました。メッセージを待機します。", flush=True)

# Graceful Shutdown 用の終了フラグと psutil インスタンスの初期化
shutdown_requested = False
PROCESS_MONITOR = psutil.Process(os.getpid())
PROCESS_MONITOR.cpu_percent(interval=None)  # 初回呼び出しでカウンターを初期化

def receive_sigterm(signum, frame):
    """KEDAやKubernetesからの終了シグナルを安全に検知する"""
    global shutdown_requested
    print("[Python Worker] KEDAからの終了シグナル（SIGTERM）を検知しました。現在のメッセージ処理が完了次第、安全に停止します。")
    shutdown_requested = True

def write_cloud_log(payload):
    """Cloud Logging / BigQueryに自動マッピングされる構造化JSONログを標準出力に吐き出す"""
    print(json.dumps(payload), flush=True)  # flush=True でリアルタイム転送を確実化

def get_cpu_usage():
    """現在のPythonプロセスの実際のCPU使用率（％）をノンブロッキングで計測する"""
    try:
        return PROCESS_MONITOR.cpu_percent(interval=None)
    except Exception as e:
        print(f"⚠ CPU使用率の計測に失敗: {e}", file=sys.stderr)
        return 0.0


def download_image_from_gcs(gcs_path):
    """GCSから画像をローカル環境にダウンロードする"""
    path_without_scheme = gcs_path.replace("gs://", "")
    parts = path_without_scheme.split("/", 1)
    bucket_name, blob_name = parts[0], parts[1]
    local_filename = os.path.basename(blob_name)
    
    bucket = STORAGE_CLIENT.bucket(bucket_name)
    blob = bucket.blob(blob_name)
    blob.download_to_filename(local_filename)
    print(f"[Python Worker] ダウンロード完了: {os.path.abspath(local_filename)}")
    return local_filename

def save_result_to_gcs(gcs_path, detected_text):
    """【修正版】EasyOCRが解析したテキストを結果保存用バケットに保存する"""
    result_bucket_name = f"ocr-results-bucket-{PROJECT_ID}"
    original_filename = os.path.basename(gcs_path)
    
    base, _ = os.path.splitext(original_filename)
    result_filename = f"{base}_result.txt"
    
    bucket = STORAGE_CLIENT.bucket(result_bucket_name)
    blob = bucket.blob(result_filename)
    
    log_content = (
        f"Timestamp: {time.strftime('%Y-%m-%d %H:%M:%S')}\n"
        f"FileName: {gcs_path}\n"
        f"Status: SUCCESS\n"
        f"DetectedText:\n{detected_text}\n"
    )
    blob.upload_from_string(log_content, content_type="text/plain; charset=utf-8")
    print(f"[Python Worker] 成果物をGCSに保存しました: gs://{result_bucket_name}/{result_filename}")

def pull_message():
    subscription_id = "ocr-task-sub"
    subscription_path = SUBSCRIBER.subscription_path(PROJECT_ID, subscription_id)

    try:
        response = SUBSCRIBER.pull(
            request={"subscription": subscription_path, "max_messages": 1, "return_immediately": True}
        )
    except Exception as e:
        print(f"Pub/Subからの受信エラー: {e}", file=sys.stderr)
        return False  

    if not response.received_messages:
        return False

    received_message = response.received_messages[0]
    ack_id = received_message.ack_id
    message = received_message.message
    
    # Go側から渡された「真のスタート絶対時刻」を復元
    go_request_time = float(message.attributes.get("go_request_time", time.time()))
    
    gcs_path = message.data.decode("utf-8")
    request_id = message.attributes.get("request_id", f"gen-py-{int(time.time()*1000)}")
    expected_text = message.attributes.get("expected", "")

    print(f"\n[Python Worker] 受信成功！ RequestID: {request_id}, GCSパス: {gcs_path}")
    
    local_filename = None
    try:
        # 1. GCSダウンロードを行う「前」に受信完了時間を計測
        duration_start = int((time.time() - go_request_time) * 1000)
        
        # 2. ダウンロード処理
        local_filename = download_image_from_gcs(gcs_path)
        
        # 🌟【CPUタイマーのリセット】
        get_cpu_usage()
        
        # 3. メイン処理（本物のEasyOCRによる推論）
        print(f"[Python Worker] 本物のEasyOCRモデルで解析中: {local_filename} ...")
        ocr_results = READER.readtext(local_filename, detail=0)
        detected_text = " ".join(ocr_results)
        print(f"[Python Worker] OCR解析結果: {detected_text}")
        
        # 🌟【CPUタイマーの計測完了】
        cpu_val = get_cpu_usage()
        
        # 4. 成果物保存
        save_result_to_gcs(gcs_path, detected_text)
        
        # 使い終わったローカルの画像ファイルは即座に削除してディスク圧迫を防ぐ
        if local_filename and os.path.exists(local_filename):
            os.remove(local_filename)
        
        # 成功時のみAckを送信
        SUBSCRIBER.acknowledge(request={"subscription": subscription_path, "ack_ids": [ack_id]})
        print("[Python Worker] Ack送信完了。キューから削除されました。\n")
        
        # 5. すべてが完了した瞬間を記録
        duration_end = int((time.time() - go_request_time) * 1000)
        
        # Go側の期待値と実際のOCR結果が部分一致しているか判定（1: 一致, 0: 不一致）
        is_match = 1 if expected_text in detected_text else 0
        
        # クラウドロギング（構造化ログ）の出力
        write_cloud_log({
            "RequestID": request_id,
            "Step": "python",
            "duration_start": duration_start,
            "duration_end": duration_end,
            "CPUUsage": cpu_val,
            "PodName": POD_NAME,
            "Expected": expected_text,
            "Detected": detected_text,
            "IsMatch": is_match  
        })
        
        return True

    except Exception as e:
        print(f"[重大エラー] 処理全体、またはGCS操作でエラーが発生: {e}", file=sys.stderr)
        
        # エラー発生時も一時ファイルが残っていれば安全に消去する
        if local_filename and os.path.exists(local_filename):
            os.remove(local_filename)

        # 処理が失敗したためメッセージを即座にPub/Subに返却（Nack）
        SUBSCRIBER.modify_ack_deadline(
            request={"subscription": subscription_path, "ack_ids": [ack_id], "ack_deadlines": [0]}
        )
        print("[Python Worker] エラーのためメッセージをキューに即座に返却しました。\n", file=sys.stderr)
        return True  # 処理サイクル自体は終わったためTrueを返し、メインループの判定へ繋ぐ

def main():
    """プログラム全体のメインエントリーポイント"""
    signal.signal(signal.SIGTERM, receive_sigterm)
    signal.signal(signal.SIGINT, receive_sigterm)
    print("[Python Worker] 起動しました。ループを開始します。")
    
    # shutdown_requested が True になるまで安全にループを実行
    while not shutdown_requested:
        has_message = pull_message()
        if has_message:
            continue
        # ポーリング負荷による無駄なノードCPU消費（＝課金）を抑えるため待機
        time.sleep(0.5)

    print("[Python Worker] 安全にシャットダウンを完了しました。プロセスを終了します。")
    sys.exit(0)

if __name__ == "__main__":
    if not PROJECT_ID:
        print("❌ エラー: 環境変数 GCP_PROJECT_ID が設定されていません。", file=sys.stderr)
        sys.exit(1)
    main()
