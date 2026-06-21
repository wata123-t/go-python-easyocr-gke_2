import http from 'k6/http';
import exec from 'k6/execution';
import { check, sleep } from 'k6';

const mapping = JSON.parse(open('./test_images/mapping.json'));
const imageFiles = [];

// 2. 100枚の画像をメモリに読み込む
for (let i = 1; i <= 100; i++) {
  const filename = `${String(i).padStart(3, '0')}.png`;
  
  imageFiles.push({
    name: filename,
    expected: mapping[filename], // JSONから正解を取得
    bin: open(`./test_images/${filename}`, 'b')
  });
}

export default function () {
  const url = 'http://34.85.112.8:8080/upload';
  
  // 順番に1枚選ぶ (0, 1, 2... 99, 0, 1...)
  const index = __ITER % imageFiles.length; 
  const targetImage = imageFiles[index];

  const incrementId = `req-${exec.vu.idInTest}-${exec.vu.iterationInInstance + 1}`;
  
  // Bodyデータ(Multipart Form)にパラメータを格納
  const data = {
    image: http.file(targetImage.bin, targetImage.name, 'image/png'),
    request_id: incrementId,          // 🌟 UUIDからインクリメントデータへ変更
    expected: targetImage.expected,   
  };

  const params = {};

  const res = http.post(url, data, params);

  check(res, {
    'Status is 200': (r) => r.status === 200,
    'Response contains success text': (r) => r.body.includes('成功'),
  });

  sleep(1); // 待機時間
}
