package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/shirou/gopsutil/v4/cpu"

	"cloud.google.com/go/pubsub"
	"cloud.google.com/go/storage"
)

// Cloud Logging 兼 BigQuery 蓄積用の構造化ログ定義
type CloudLogPayload struct {
	RequestID     string  `json:"RequestID"`
	Step          string  `json:"Step"`
	DurationStart int64   `json:"duration_start"` // GCS書き込み完了までのミリ秒
	DurationEnd   int64   `json:"duration_end"`   // Pub/Sub送信完了までのミリ秒
	CPUUsage      float64 `json:"CPUUsage"`       
	PodName       string  `json:"PodName"`
	Expected      string  `json:"Expected"`
}

// 構造化JSONログを標準出力に吐き出す補助関数
func writeCloudLog(payload CloudLogPayload) {
	jsonData, err := json.Marshal(payload)
	if err != nil {
		log.Printf("❌ ログのJSON化に失敗: %v", err)
		return
	}
	fmt.Println(string(jsonData))
}

func main() {
	http.HandleFunc("/upload", uploadHandler)
	fmt.Println("[Go API] サーバーがポート 8080 で起動しました。")
	if err := http.ListenAndServe(":8080", nil); err != nil {
		fmt.Printf("サーバー起動エラー: %v\n", err)
	}
}

func uploadHandler(w http.ResponseWriter, r *http.Request) {
	// 🌟 全体の処理時間を計測するためのスタート時間
	startTime := time.Now()
	
	// 🌟【重要】ここで一度呼び出して、このPodのCPUストップウォッチを「リセット（初期化）」します。
	// これにより、システム起動時からの古い歴史をすべて切り捨て、このリクエスト処理のスタート地点とします。
	_, _ = cpu.Percent(0, false)
	
	// 🌟【外的要因の排除】現在の絶対時刻を「秒.ミリ秒」の文字列（例: "1717693201.234"）として生成
	goRequestTime := fmt.Sprintf("%f", float64(startTime.UnixNano())/1e9)

	if r.Method != http.MethodPost {
		http.Error(w, "POSTメソッドのみ受け付けます", http.StatusMethodNotAllowed)
		return
	}

	projectID := os.Getenv("GCP_PROJECT_ID")
	podName := os.Getenv("POD_NAME") 
	if podName == "" {
		podName = "local-go-pod"
	}
	topicID := "ocr-task-topic"
	bucketName := fmt.Sprintf("ocr-images-bucket-%s", projectID)

	if projectID == "" {
		log.Println("❌ エラー: 環境変数 GCP_PROJECT_ID が設定されていません")
		http.Error(w, "サーバー設定エラー (GCP_PROJECT_ID が不足しています)", http.StatusInternalServerError)
		return
	}

	requestID := r.FormValue("request_id")
	expectedText := r.FormValue("expected")

	if requestID == "" {
		requestID = fmt.Sprintf("gen-%d", time.Now().UnixNano()) 
	}

	file, header, err := r.FormFile("image")
	if err != nil {
		http.Error(w, "ファイルの取得に失敗しました: "+err.Error(), http.StatusBadRequest)
		return
	}
	defer file.Close()

	ext := filepath.Ext(header.Filename)
	if ext == "" {
		ext = ".png"
	}
	fileName := fmt.Sprintf("%s%s", requestID, ext)

	ctx := context.Background()

	// 1. GCSへのアップロード
	storageClient, err := storage.NewClient(ctx)
	if err != nil {
		log.Printf("❌ GCSクライアント作成失敗: %v\n", err)
		http.Error(w, "GCSクライアント作成失敗: "+err.Error(), http.StatusInternalServerError)
		return
	}
	defer storageClient.Close()

	gcsObject := storageClient.Bucket(bucketName).Object(fileName)
	gcsWriter := gcsObject.NewWriter(ctx)
	if _, err := io.Copy(gcsWriter, file); err != nil {
		log.Printf("❌ GCS書き込み失敗: %v\n", err)
		http.Error(w, "GCS書き込み失敗", http.StatusInternalServerError)
		return
	}
	gcsWriter.Close()

	// GCS書き込み完了までの期間をミリ秒で計測
	durationStart := time.Since(startTime).Milliseconds()

	realGCSPath := fmt.Sprintf("gs://%s/%s", bucketName, fileName)

	// 2. Pub/Subへのメッセージ送信
	pubsubClient, err := pubsub.NewClient(ctx, projectID)
	if err != nil {
		log.Printf("❌ Pub/Subクライアント作成失敗: %v\n", err)
		http.Error(w, "Pub/Subクライアント作成失敗: "+err.Error(), http.StatusInternalServerError)
		return
	}
	defer pubsubClient.Close()

	t := pubsubClient.Topic(topicID)
	result := t.Publish(ctx, &pubsub.Message{
		Data: []byte(realGCSPath),
		Attributes: map[string]string{
			"request_id":      requestID,
			"expected":        expectedText,
			"go_request_time": goRequestTime, // 🌟【連携】生成した絶対時刻をここで注入
		},
	})

	// 送信完了を待機
	_, err = result.Get(ctx)
	if err != nil {
		log.Printf("❌ Pub/Sub送信失敗: %v\n", err)
		http.Error(w, "Pub/Sub送信失敗", http.StatusInternalServerError)
		return
	}

	// 🌟 送り出し（Pub/Sub送信完了）までの期間をミリ秒で計測
	durationEnd := time.Since(startTime).Milliseconds()
	
	// 🌟 2. 【変更】すべての処理が終わった「直後」に、もう一度呼び出す！
	// ストップウォッチの仕組みにより、「1」のリセットから「2」の現在までの
	// 純粋なリクエスト処理期間（数十〜数百ミリ秒間）だけの本物の平均CPU使用率がカチッと取得できます。
	percent, _ := cpu.Percent(0, false)
	var cpuVal float64
	if len(percent) > 0 {
		cpuVal = percent[0]
	}
	
	// クラウドロギング（構造化ログ）の出力
	writeCloudLog(CloudLogPayload{
		RequestID:     requestID,
		Step:          "go",
		DurationStart: durationStart,
		DurationEnd:   durationEnd,
		CPUUsage:      cpuVal, 
		PodName:       podName,
		Expected:      expectedText,
	})

	w.WriteHeader(http.StatusOK)
	w.Write([]byte("画像アップロード & パイプライン投入 成功！\n"))
}
