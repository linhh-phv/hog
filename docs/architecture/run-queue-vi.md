# hog — thiết kế hàng chờ (`hog run`)

> Trạng thái: đã có phần lõi (luật, sổ phiếu, phần canh, `hog run` / `hog queue`), phần nền luôn sống (mục 9), cửa cho phiên Claude (mục 11) và phần hiện trong app thanh menu.
> Số đo trong tài liệu là đo trên một máy macOS 16 GB, tháng 12/2026.

## 1. Bài toán

Máy dev chạy nhiều phiên trợ lý cùng lúc, mỗi phiên tự mở test, build, kiểm kiểu. Từng lệnh thì vừa máy, cộng lại thì không: RAM đầy, macOS nén rồi đẩy ra ổ đĩa, không kịp nữa thì nhân
không trả lời và máy khởi động lại (`watchdog timeout`). Đọc báo cáo panic thấy hai kiểu khác nhau:

| Kiểu | Bộ nhớ lúc sập | Diễn biến |
| --- | --- | --- |
| cộng dồn | bộ nén giữ 10,6 GB, `kern.memorystatus_level` = 12 | nhiều lệnh nặng chạy cùng lúc, tụt trong nhiều phút |
| một khối khổng lồ | 15,3 GB bị ghim, không nén được | một tiến trình xin ~15 GB bộ đệm ảnh trong khoảng 1,5 giây |

Kiểu đầu cần **xếp hàng**. Kiểu sau không người canh nào kịp, cần **trần của nhân** (mục 7).

## 2. Nguyên tắc đổi tới đâu

Trước đây hog chỉ đo và giải thích, người quyết định. Từ nay có hai vùng, ranh giới là **ai mở**:

- **Lệnh giao cho hog** (`hog run`, và lệnh nặng của phiên Claude đi qua cửa ở mục 11): hog tự quyết chạy ngay hay chờ, tạm dừng, dừng hẳn. Người gọi đã đồng ý bằng cách gọi,
  người đặt cửa đã đồng ý bằng cách đặt.
- **Mọi thứ khác** (app, hệ thống, lệnh không qua hog): như cũ — nhìn, giải thích, dừng chỉ khi người bấm, qua đủ cổng G1–G8. RAM của chúng vẫn được tính, vì mức trống là số đo của cả máy.

Máy được chạy tải cao. Máy không được sập.

## 3. Giới hạn

Phần trăm RAM của máy; đọc từ `~/.config/hog/config.json` › `queue`, thiếu khoá nào giữ mặc định khoá đó. File hỏng thì dùng mặc định và nói ra, không bao giờ dừng.

| Khoá | Lúc máy rảnh | Lúc có người ngồi máy (`busyHours`) | Nghĩa |
| --- | --- | --- | --- |
| `budgetPct` | 60 | 25 | tổng phần các lệnh được xin cùng lúc |
| `keepFreePct` | 20 | 30 | còn trống ít nhất chừng này sau khi cho vào |
| `brakePct` | 15 | 20 | đang chạy mà thấp hơn thì có lệnh phải nhường |

Chung: `defaultRamGb` 3 · `cpuIdlePct` 25 · `minDiskGb` 8 · `stuckMinutes` 10. **Phanh không bao giờ dưới 15** dù file ghi gì: đã có máy 16 GB sập khi mức này là 12.

## 4. Sổ phiếu: không có máy chủ để mà sập

Mỗi lệnh là một file `<pid>.json` trong một thư mục chung của người dùng (`/tmp/hog-queue-<uid>`, đổi bằng `HOG_QUEUE_DIR`). Mọi `hog run` đọc cùng thư mục, áp cùng một luật nên tự ra cùng kết quả.

- Phiếu chết theo tiến trình giữ nó; `/tmp` sạch sau khi khởi động lại ⇒ không có khoá mồ côi.
- Ghi ra file phụ rồi đổi tên ⇒ không ai đọc phải phiếu viết dở. Lúc xét lượt giữ thư mục `lock` vài mili giây; khoá quá 5 giây là của tiến trình đã chết.
- Khuôn phiếu là **hợp đồng với công cụ khác** cùng xếp hàng trên máy: `id, state, rank, at, ram, alone, name, where, beat, since, used, peak, why`; thời gian là mili giây, dung lượng là GB, trường lạ
  thì bỏ qua. `front` (không bắt buộc) là lúc bắt đầu đứng đầu hàng mà chưa vào được. `frozen`, `soft`, `firm` và `by` là của riêng hog; lệnh đang tạm dừng vẫn ghi `state: running` để bên kia vẫn tính phần
  của nó, `soft` là phần xin do hog đoán, `firm` là lệnh đang thay đổi thứ ở ngoài máy mà ngoài ra không còn gì đáng tạm dừng (mục 6), `by: keeper` là lệnh phần nền đang canh hộ.
- `root` là gốc cây của lệnh, `held` là mọi tiến trình đang bị giữ lại lúc tạm dừng (PID + giờ khởi chạy). `held` ghi ra đĩa **trước** khi gửi `SIGSTOP`, chờ đĩa tối đa 30 ms: người canh có chết
  thì ai nhận lại phiếu cũng biết phải cho cái gì chạy tiếp. `root` phải là tiến trình còn sống: gốc xong mà việc nó mở còn chạy thì người canh đổi `root` sang một tiến trình còn sống trong cây.
- Phiếu chờ mà `beat` cũ quá 20 giây (bình thường ghi lại mỗi 2 giây) là của một tiến trình đang bị dừng hay treo, vd bấm Ctrl-Z trong terminal: nó giữ chỗ trong sổ nhưng không giữ chân ai, tỉnh lại thì về
  đúng chỗ cũ.
- `<pid>.cancel` là lời xin dừng: tiến trình giữ phiếu tự thấy, tự dọn cây của mình. `<pid>.first` xin lên đầu hàng, `<pid>.resume` xin chạy tiếp ngay.
- `off` là công tắc tạm ngưng điều phối, tự hết hạn: lệnh mới chạy thẳng, cửa ở mục 11 im lặng, không ai bị dừng. Lệnh đang chờ thì ra **lần lượt**, cách nhau 5 giây: cả hàng ùa ra trong một giây đúng là
  kiểu sập cộng dồn ở mục 1. Còn lại đúng một cái phanh: máy sắp cạn hẳn RAM (dưới nửa mức phanh) thì vẫn tạm dừng, vì người tắt điều phối không hề muốn máy sập.
- Lời xin (`.cancel`, `.first`, `.resume`) chỉ ghi khi phiếu còn đó, và lệnh mới xoá lời xin cũ mang đúng số của mình trước khi vào hàng: số tiến trình được dùng lại, lệnh sau không được chịu lời xin dành cho lệnh
  trước. Hai lệnh cùng được đưa lên đầu thì người bấm sau đứng trước.
- Nhật ký `~/.local/state/hog/queue.jsonl` sống qua lần khởi động lại ⇒ máy sập thì biết lúc đó đang chạy gì. Ngoài `start`, `end`, `timeout`, `pause`, `resume` còn có hai dòng của cửa (mục 11): `light` là
  người gọi nói "nhẹ thôi" và được tin, `blocked` là một lệnh dừng quá rộng bị từ chối (tên lệnh đã che thứ bí mật, kèm lý do). Dòng `end` và `pause` có `why` khi hog là bên quyết: `cancelled`, `share` (quá phần đã
  xin), `memory`, `paused` (nghỉ quá lâu), `stuck`, `signal`; `note` là cùng lý do viết thành lời cho bên gọi, app thì tự đặt câu cho người đọc từ `why`.

## 5. Vào lượt

Đúng thứ tự đến; `--urgent` đứng trước, `--yield` đứng sau. Lệnh đầu hàng vào khi:

```text
trống đo được − mức chừa − (phần các lệnh đang chạy đã xin mà chưa dùng) ≥ phần lệnh này xin
```

và tổng phần đã xin không quá `budgetPct`, ổ còn đủ chỗ, macOS không báo căng, CPU còn rảnh (hai điều cuối của lệnh đầu tiên thì không xét CPU). Không đo được RAM trống ⇒ mỗi lúc một lệnh, không kẹt.
Lệnh đang tạm dừng đi trước mọi lệnh mới. Gọi `hog run` bên trong một `hog run` thì chạy thẳng: phần của lệnh ngoài đã tính cho cả cây.

**Dùng máy cho hết sức mà không quá sức:**

- **Giữ chỗ theo mức dùng thật.** Phút đầu giữ đủ phần đã xin; sau đó chỉ giữ đỉnh đo được × 1,3. Lệnh thường xin thừa rất nhiều (đo thấy: xin 4 GB, mười phút chỉ dùng 0,7 GB, sáu lệnh khác đứng chờ trong
  khi máy còn trống gần 10 GB). Lệnh nào về sau phình lại thì đã có tạm dừng đỡ. Chỉ áp cho lệnh do hog canh: công cụ khác cùng hàng không biết tạm dừng nên giữ nguyên phần của nó.
- **Lệnh vừa chỗ chen qua lệnh đứng đầu đang kẹt**, tối đa 3 phút kể từ lúc lệnh đó lên đầu hàng. Sau đó không ai chen được nữa, việc đang chạy vơi dần và nó tới lượt: không lệnh nào bị bỏ đói. Tính từ
  lúc lên đầu chứ không từ lúc vào hàng, nếu không thì hàng càng đông luật này càng mất tác dụng. Lệnh được người đưa lên đầu thì không ai chen.
- **Chỉ giữ chỗ khi chờ thì có ích.** Tính thử: việc trong hàng xong hết thì lệnh đó vừa chỗ không? RAM do app chiếm thì chờ bao lâu cũng vậy, nên không bắt ai chờ theo: một lệnh xin 8 GB trên máy chỉ cho
  được 4 không được khoá cả hàng.
- **Việc ở lại lâu không phải việc sắp xong.** Lệnh phần nền canh hộ, và lệnh có phần xin do hog đoán đã chạy quá nửa giờ (một máy chủ để mở cả ngày), không chiếm phần của hàng, không giữ chân lệnh
  `--alone`, không ai chờ nó xong. RAM của nó đã nằm trong số đo.

## 6. Canh lệnh đang chạy

Cộng `phys_footprint` của cả cây (gồm phần đã nén, đã ra ổ, bộ nhớ GPU). Cây nhận bằng PID + giờ khởi chạy, giữ cả con có cha đã thoát. Chỉ dùng lời gọi hệ thống: lúc cạn RAM thì chính việc mở một
lệnh phụ là thứ bị treo.

**Nhịp:** 250 ms; 50 ms khi vừa chạy, phình nhanh, quá 60 % phần xin, hoặc máy gần phanh. Một nhịp tốn khoảng 1 ms CPU. Đo với chương trình phình 13 GB/s, trần 0,3 GB: nhịp 250 / 100 / 50 ms thì dừng
được ở 1,2 / 1,1 / 0,6 GB.

**Cây gồm những ai.** Con cháu theo cha, giữ cả con có cha đã thoát. Shell của phiên Claude đứng đầu một nhóm tiến trình riêng, nên mọi thứ trong nhóm đó cũng thuộc cây: `(x &)`, hay `nohup x &` ở dòng cuối, mất
cha trước khi ai kịp nhìn. Lệnh của `hog run` chung nhóm với người gọi nên chỉ theo cha; thứ lọt ra thì phần nền nhặt (mục 9). App và phiên Claude mà cha đã thoát thì thuộc về người dùng, không thuộc lệnh đã mở nó.

**Vượt 110 % phần xin:** cắt ngay tiến trình lớn nhất, phần còn lại có 2,5 giây tự dọn. Mã 137.

**Phần xin do hog đoán** (`--soft`, cửa ở mục 11 dùng) thì vượt không phải lỗi của ai, nên nó **đi theo mức dùng thật**, còn tạm dừng hay dừng thì chỉ khi máy cạn:

- vượt thì nâng lên đỉnh × 1,2, để các lệnh sau tính đúng;
- sau 2 phút mà dùng ít hơn hẳn thì hạ xuống đỉnh × 1,2: một máy chủ mở để thử, một bản dựng chạy xong còn đứng đó, không giữ chỗ của lệnh khác hàng giờ;
- đứng yên 10 phút không dùng CPU: không dừng, chỉ hạ xuống mức đang dùng;
- máy không trống tới mức đoán thì vào với phần đang có (từ 1 GB): sau 1 phút nếu việc đang chạy có xong hết cũng không đủ, sau 3 phút nếu đã có được quá nửa. Máy mở nhiều app có thể không bao giờ trống
  tới con số đoán.

**Máy sắp cạn** (dưới phanh 3 giây, macOS báo nguy hiểm, hoặc đang tụt nhanh tới mức còn dưới 1 giây):

1. **Tạm dừng** (`SIGSTOP`) cả cây của lệnh phải nhường: hạng thấp nhất, rồi lệnh vào sau cùng. Đang tụt rất nhanh thì lệnh đang phình tự dừng luôn, không đợi tới lượt nhường. Người canh nào tới lượt mà
   3 giây không nhường (nó treo) thì lệnh kế cũng nhường, 1 giây nếu máy sắp cạn hẳn: một người canh hỏng không được giữ chân những người khác.
   Trong lúc tạm dừng, nhịp nào cũng soát lại: thứ gì trong cây còn chạy (vừa sinh ra, lỡ mất tín hiệu vì đang đổi sang chương trình khác, hay bị ai cho chạy tiếp) thì dừng lại lần nữa.
2. Đủ chỗ trở lại thì **chạy tiếp** (`SIGCONT`), từng lệnh một, cũ trước. Không mất gì.
3. Sau 10 giây vẫn cạn thì mới **dừng hẳn** một lệnh. Tạm dừng quá 15 phút cũng dừng hẳn, để phiên gọi nó không treo mãi.

**Đứng yên** 10 phút không dùng CPU: lệnh tự khai phần xin thì coi như treo, dừng. CPU tính cả phần của những con đã xong, nên một lệnh gồm nhiều bước ngắn không bị tưởng là đứng yên.

**Chương trình đang thay đổi thứ ở ngoài máy thì không đụng.** Một `psql` bị cho nghỉ giữa giao dịch thì bảng trên máy chủ vẫn khoá, và mọi người dùng bảng đó đứng theo. Danh sách là dữ liệu: `Resources/outside/*.json`
(khách cơ sở dữ liệu, `git push`, deploy, nộp app, lệnh qua `ssh`…), thêm hoặc sửa ở `~/.config/hog/outside.d/`.

- Được chừa: chính chương trình đó, thứ đang **đổ dữ liệu vào nó qua ống** (`xuất | psql`, kể cả khi `hog run` chỉ bọc vế trái), và những tiến trình cha đang đợi nó. Hai loại sau chỉ được chừa khi mỗi cái dưới 1 GB.
- **Phần còn lại của lệnh thì phanh như mọi lệnh.** `git push` có hook chạy test, hay một bản dựng nằm cạnh một lượt đẩy dữ liệu: phần nặng vẫn nghỉ, vẫn dừng. Miễn phanh cho cả cây là sai: đã có máy 16 GB sập ở mức
  trống 12, mà một hook như vậy ăn vài GB.
- Phải dừng hẳn một lệnh còn đang ghi ra ngoài: dừng phần nặng ngay cho RAM trở lại, cho shell đứng yên để không bước nào mới bắt đầu, đợi phần kia xong (tối đa 10 phút) rồi mới dừng nốt. Người bấm dừng thì
  dừng hết ngay.
- Ngoài phần được chừa mà còn dưới 0,3 GB thì tạm dừng chẳng được gì: phiếu ghi `firm`, người canh khác chọn lệnh kế. Riêng một khách cơ sở dữ liệu tự nó phình quá 1 GB thì tới lúc máy sắp cạn hẳn vẫn phải nghỉ,
  sau mọi lệnh khác, và chỉ chạy tiếp khi đã đủ chỗ.

**Thời gian không ai nhìn thì không tính.** Hai nhịp canh cách nhau quá 5 giây (máy ngủ, hog bị dừng, đồng hồ chỉnh lại) thì mọi mốc dời theo phần dư: gập máy nửa giờ không biến một lệnh đang chạy thành lệnh
đứng yên nửa giờ. Phút chờ trong hàng cũng vậy.

**Không bao giờ chờ ai.** Vòng canh đọc mức RAM trống của máy trên luồng của nó; cây tiến trình thì hỏi ở một luồng riêng, quá nửa giây chưa trả lời thì dùng danh sách trước. Lý do: đo được macOS giữ lời gọi liệt
kê mọi tiến trình (`KERN_PROC`, thứ `ps` dùng) từ 6 giây tới cả phút trong lúc một app đang được mở trong máy ảo iOS. Các lời gọi hog dùng (`proc_listallpids`, `proc_pidinfo`, `proc_pid_rusage`) không bị giữ theo,
nhưng người canh thì không được sống nhờ điều đó. Ghi phiếu cũng ở luồng riêng: lúc máy tràn ra ổ, ghi một file nhỏ có thể mất vài giây.

## 7. Trần của nhân (`--cap`)

`RLIMIT_AS` đặt thẳng một số nhỏ thì macOS từ chối, vì tiến trình nào cũng có sẵn khoảng 466 GB bản đồ địa chỉ. Đặt bằng *phần đang có + X* thì nhân chặn thật, con cháu thừa hưởng, và chặn được cả bộ đệm
ảnh (`IOSurface`) — thứ đã làm sập máy ở mục 1. hog tự gọi lại chính nó (`hog __exec`) để đặt trần rồi biến thành lệnh thật.

Trần tính theo địa chỉ, không theo RAM dùng thật, nên công cụ giữ chỗ trước (V8, WebAssembly) cần dư nhiều: đo thấy `node`, `git`, `python3` chạy được từ 1 GB, `node` có WebAssembly 16 GB, `deno` 64 GB. Vì
vậy đây là lựa chọn của từng lệnh, không bật chung.

## 8. hog hỏng thì sao

- Mỗi lệnh có người canh riêng: một người canh chết không kéo theo lệnh khác, và phiếu của nó hết giá trị ngay.
- Vòng chờ và vòng canh không ép kiểu, không chia hay đổi số có thể bẫy; đọc ghi hỏng thì bỏ qua nhịp đó.
- Thư mục hàng không dùng được (bị thay bằng liên kết, của người khác): vẫn chạy, vẫn canh RAM, chỉ không xếp hàng.
- `hog run` nhận `SIGINT` / `SIGTERM` / `SIGHUP` thì dọn cây của mình trước khi thoát: không để lệnh nào chạy tiếp mà không ai canh.
- Lời nói không được làm hại việc canh: người đọc thông báo bỏ đi (`… 2>&1 | head`) hay ngừng đọc thì hog mất câu đó chứ không chết, không kẹt. Lệnh bên trong vẫn nhận tín hiệu đường ống như bình thường.
- hog bị tắt cưỡng bức (`SIGKILL`) thì lệnh chạy tiếp và **phần nền nhận canh** trong khoảng một giây (mục 9); nếu đúng lúc đang tạm dừng thì được cho chạy tiếp. Riêng `hog run` gõ trong một nhóm lệnh của terminal:
  nhóm mất cha mà đang bị tạm dừng thì chính macOS gửi `SIGHUP` rồi `SIGCONT`, lệnh kết thúc chứ không đứng im.

## 9. Phần nền luôn sống (`hog keeper`)

Không phần mềm nào hứa được là không bao giờ chết, nên hai điều này giữ cho cái chết không thành chuyện:

- **Không ai cần nó để xếp hàng hay để được canh.** Mỗi `hog run` tự làm việc đó. Phần nền chết thì hàng vẫn chạy.
- **launchd bật lại nó ngay** (`KeepAlive`): đo ba lần tắt đột ngột, lần nào cũng có lại sau khoảng 0,05 giây. Mọi thứ nó biết đều đọc lại từ file, nên bật lại không mất gì.

Nó nhặt những thứ rơi qua kẽ, mỗi giây một lượt, không mở lệnh ngoài nào:

- **Người canh của một lệnh bị tắt cứng.** Phiếu ghi sẵn gốc cây (`root`) và danh sách đang bị tạm dừng (`held`), ghi **trước** khi gửi `SIGSTOP`. Ai đọc hàng trước (một `hog run` khác, app, hay phần nền) thì
  người đó cho chạy tiếp những gì đang bị giữ rồi chuyển phiếu sang tên chính lệnh ấy; phần nền thấy và canh tiếp. Không có bước này thì một lệnh có thể đứng im mãi mãi.
- **Chính phần nền chết hay được thay lúc đang tạm dừng ai đó.** Phần nền mới nhận phiếu nào cũng cho chạy tiếp trước rồi mới canh, máy còn thiếu RAM thì vài giây sau tạm dừng lại. Bị yêu cầu thoát (`SIGTERM`:
  cập nhật, gỡ, đăng xuất) thì nó thả hết trước khi thoát. Không còn phần nền nào nữa thì phiếu tạm dừng quá 2 phút không ai ghi lại sẽ được người đọc hàng kế tiếp cho chạy tiếp.
- **Lệnh nặng của phiên Claude không qua cửa** (phiên mở từ trước khi lắp cửa, cửa hỏng, lệnh bộ nhận diện bỏ sót): cả cây giữ từ 1 GB trở lên thì được ghi vào sổ để người đang chờ biết, và nhường trước khi
  máy thiếu RAM. Nó không chiếm phần của hàng, không bắt lệnh `--alone` chờ: RAM của nó đã nằm trong số đo. Chỉ xét lệnh shell của phiên; máy chủ công cụ và tiến trình phụ của chính Claude thì để yên.
- **Thứ lệnh của phiên bỏ lại** (`nohup … &`, `(… &)`), từ 1 GB: cha đã mất nên chỉ còn biến môi trường `CLAUDECODE=1` mà Claude Code đặt cho mọi lệnh là nói được nó từ đâu ra. macOS giấu môi trường của chương trình
  hệ thống (shell chẳng hạn) nên hỏi cả những gì chạy bên dưới. Ba thứ không bao giờ nhận, kể cả khi do một lệnh mở: app, thứ gắn với một cửa sổ terminal, và dịch vụ cả máy dùng chung mà danh mục đã biết
  (Watchman, Gradle daemon, `tmux`…). Lượt tìm này đi qua mọi tiến trình, tốn khoảng 1 ms, hai giây một lần.

App do người mở (trình duyệt, editor…) không bao giờ bị đụng.

Phần nền chạy dưới launchd nên **không đọc được** `~/Desktop`, `~/Documents` (macOS chặn): sổ của nó nằm ở `~/.local/state/hog/`, và nó chỉ hỏi nhân về tiến trình, không mở file trong thư mục dự án.

**Chạy thử không được đụng máy thật.** Số đo giả (`HOG_QUEUE_TEST`) chỉ có tác dụng khi đi cùng một thư mục hàng riêng (`HOG_QUEUE_DIR`), và phần nền khi đó không nhìn phiên Claude nào của máy: đã có lần một bản chạy thử tưởng máy cạn RAM và cho một
lệnh thật nghỉ gần một phút.

`hog keeper status` cho biết nó có đang sống không (nhịp ghi mỗi 5 giây ở `keeper.json`).

**Cập nhật hog** (`scripts/install.sh`): bản mới phải tự chạy được một lệnh thật rồi mới thay, thay nguyên khối; phần nền không lên với bản mới thì trả bản cũ về. Lệnh đang chờ và đang chạy không bị đụng: người
canh của chúng là tiến trình riêng.

## 10. Lệnh và mã thoát

```text
hog run [--ram GB] [--name chữ] [--where chữ] [--urgent | --yield] [--alone] [--wait phút] [--cap GB] -- <lệnh…>
hog queue [--json]          hog queue cancel|first|resume <số>          hog queue off [--minutes 60] | on
hog enter --for $$ [--soft] [--kind chữ] [các cờ của hog run]          hog gate          (mục 11)
hog keeper status
```

Một đối số có dấu cách là cả câu lệnh shell. Lời của hog chỉ ra stderr, stdout là của lệnh. Mã thoát là của lệnh, hoặc `75` chưa tới lượt (chưa chạy gì) · `127` không chạy được · `130` bị huỷ · `137` bị dừng ·
`2` dùng sai / xin quá sức máy. Lệnh con thấy `HOG_RUN=<số>`; `HOG_RUN_ALIAS` đặt thêm một tên biến cho công cụ khác cùng hàng.

## 11. Cửa cho phiên Claude (`hog gate`, `hog enter`)

Claude Code gọi một hook trước mỗi lệnh. `hog gate` là hook đó: đọc JSON ở stdin, trả JSON hoặc im lặng.

| Lệnh của phiên | hog trả lời |
| --- | --- |
| nhẹ, hoặc đã ở trong hàng (`hog run`, `hog enter`, `<công cụ> heavy …`) | im lặng: chạy đúng như đã gõ |
| nặng, máy còn chỗ | thêm một dòng xin lượt ở trước, lệnh gốc nguyên văn ở dòng sau |
| nặng, máy hết chỗ, phiên chính | như trên và cho chạy nền. Phiên được báo: đứng thứ mấy, vì sao chờ, xong sẽ có thông báo |
| nặng, máy hết chỗ, agent phụ hoặc phiên một lượt (`claude -p`) | như trên nhưng chờ tại chỗ, tối đa 10 phút: chúng trả lời xong là hết, việc để ở nền mất theo |
| bật thứ ở lại lâu (máy ảo, container) mà thiếu RAM | từ chối, kèm cần bao nhiêu và đang trống bao nhiêu |
| dừng tiến trình quá rộng, tắt máy, đóng app của người dùng, dừng chính hog | từ chối, kèm cách làm đúng |
| nặng, trong Monitor | từ chối, kèm cách gọi `hog run`: Claude Code không cho hook sửa lệnh của Monitor |

Hook không nói "cho phép" hay "không": quyền chạy vẫn do luật của phiên. Phiên Claude cũng không tắt được hàng (`hog queue off`), công tắc đó của người ngồi máy.

**Vào cửa bằng chính shell của phiên.** Dòng thêm vào:

```text
hog enter --for $$ --soft --ram 3 --wait 240 --kind jest --where web-app --name '…'; case $? in 75|130|137|143) exit;; esac
<lệnh gốc, nguyên văn>
```

Không bọc trong `bash -c`, nên `cd`, biến, hàm, heredoc, dấu trích dẫn giữ đúng nghĩa, `cd` còn hiệu lực ở lệnh sau, mã thoát là của lệnh gốc. `hog enter` mở một tiến trình canh tách khỏi shell (phiên riêng
của nhân, chỉ giữ stderr), tiến trình đó giữ phiếu từ lúc chờ tới lúc xong; tới lượt thì shell được hạ mức ưu tiên và đi tiếp, từ đó áp đúng mục 6 cho cả cây của shell. `--for` phải là một tiến trình cha của lệnh gọi: gõ nhầm số thì từ chối chứ không canh nhầm ai.

- Shell xong thì người canh **nhả stderr ngay**, người đọc kết quả không phải đợi hog.
- Shell xong mà để lại việc nặng (`nohup … &`, từ 0,3 GB) thì hog **canh tiếp** tới khi việc đó xong: đây là một trong những thứ đã làm sập máy. Thứ nhỏ hơn thì thả sau vài giây; thứ đứng yên 10 phút
  (một máy chủ chẳng hạn) thì chỉ thả chỗ, không dừng. Shell thoát ngay trong một mili giây cũng vậy: người canh ghi nhớ nhóm tiến trình của nó trước khi cho nó đi tiếp.
- Phiên bỏ cuộc lúc còn đang chờ thì phiếu tự rút.
- Lúc phải dừng (137) hog nói lý do trước rồi mới dừng: shell mất thì không còn ai đọc.

**Đọc câu lệnh.** Một bộ đọc duy nhất (`ShellReader`) cho cả hai câu hỏi *nặng không* và *dừng quá rộng không*: nháy, `\`, chú thích, heredoc với mọi kiểu dấu kết thúc, `$(…)` / backtick / `<(…)` ở đúng
chỗ shell chạy chúng (trong nháy đơn là chữ, trong nháy kép và heredoc không nháy là lệnh), `&` dính liền chữ, nhóm, hàm, `case`. Đọc một lượt, chi phí theo độ dài: câu 300 KB mất 2–20 ms. `ShellWalk` đi theo câu
lệnh như shell đi: `cd`, biến, mảng, đối số, vòng `for` (thử từng giá trị), hàm, `eval`, `bash -c`, `find -exec`, `xargs`, lệnh bọc ngoài (`nice`, `timeout`, `sudo -u`, `poetry run`…), script được gọi (có đuôi `.sh`, hoặc
dòng đầu là `#!…sh`), script do chính câu lệnh đó sắp ghi ra, và `scripts` trong `package.json` gần nhất (`npm run ci`, `yarn ci`, `node --run ci`). Không chạy gì, chỉ đọc file nhỏ, và có chặn trên (số lệnh, số byte, số tầng).

**Nhận ra lệnh nặng.** Nghiêng về bắt nhầm: nhầm thì tốn một lượt chờ, sót thì có thể mất máy. Chữ chỉ *nhắc tên* lệnh (`git commit -m 'sửa `yarn test`'`) thì không tính: commit mà phải chờ lượt thì lúc chạy có thể gom nhầm thứ khác.
`NODE_OPTIONS=--max-old-space-size=8192` tính như `node` tự xin heap lớn. Lệnh chạy trong container đang có sẵn (`docker exec app yarn build`) thì vào hàng chứ không bị từ chối; RAM của nó nằm trong máy ảo nên hog không học gì từ nó.
Tên công cụ, từ khoá trong `package.json`, thư viện nặng và RAM mặc định của từng họ là dữ liệu: `Resources/queue/*.json`, thêm hoặc sửa ở
`~/.config/hog/queue.d/`. Tìm trên cả ổ (`find /`, `grep -r … ~`) cũng vào hàng: gần như không tốn RAM nhưng ăn vài nhân CPU cả phút, người khác cần thấy nó. Đo trên 20.347 lệnh thật của một ngày: 657 lệnh nặng; giữa 0,07 ms, 99 % dưới 16 ms, lâu nhất 0,07 giây.
Cả vòng hỏi cửa (mở `hog gate`, đọc, trả lời) khoảng 15 ms, với một heredoc 300 KB là 30 ms. Cố ý không theo: `make` không nêu đích, lệnh gửi đi máy khác (`ssh`) hay vào `tmux`, và lệnh nằm trong chuỗi của Python hay Node; phần nền vẫn thấy cây tiến trình khi nó lên 1 GB. Người canh của một shell: 4 MB RAM, 0,12 giây CPU trong 6 giây đầu.

**Xin bao nhiêu.** Đỉnh lớn nhất trong 5 lượt gần nhất **cùng loại**, cùng chỗ (không có thì cùng dự án) trong nhật ký, nhân 1,2. Chưa có thì theo họ. Loại = họ công cụ + chạy trên bao nhiêu: `jest:files` (nêu đích danh vài file),
`jest:part` (một thư mục, một mẫu), `jest:all` (cả bộ). Năm lượt chạy một file (0,35 GB) không nói gì về cả bộ (3 GB): học lẫn nhau thì nhiều bộ test lớn vào cùng lúc. Lượt hẹp hơn, và dòng nhật ký cũ chưa ghi loại, chỉ được nâng phần xin
lên trên mặc định của họ, không bao giờ hạ xuống. `hog run` cũng ghi họ, nên cửa học được từ cả hai lối vào.

**Người gọi nói "nhẹ thôi":** `HOG_LIGHT="lý do" <lệnh>`. Tin khi máy còn dư, ghi vào nhật ký; máy chật thì vẫn xếp hàng. (`<TÊN>_LIGHT` của công cụ khác cùng hàng cũng nhận.)

**Dừng quá rộng.** Trên macOS mọi thứ sau mẫu của `pkill` đều là một mẫu nữa: `pkill -f '<mẫu>' -u $(id -u)` khớp cả `--user-data-dir`, đã từng đóng trình soạn thảo cùng mọi phiên trong đó. Từ chối:

- mẫu chung (`node`, `code`, `zsh`…), kể cả viết `node|jest`, `[n]ode`, `/node`, và mẫu gần như khớp mọi thứ (`/`, `.*`);
- cờ sau mẫu; chỉ nêu người dùng mà không có mẫu (`pkill -u "$(id -u)"`, `killall -u $USER`), hoặc mẫu là một biến chưa biết giá trị; `pkill -v`; `kill -1` cho tất cả;
- danh sách tiến trình quá rộng **đi tới** `kill`: `kill $(pgrep node)`, `PIDS=$(pgrep -f node); kill $PIDS`, `ps aux | grep node | awk … | xargs kill`, `while read p; do kill $p; done`. `pgrep` tự nó chỉ liệt kê: `kill 123; pgrep -fl node` thì cho qua;
- `shutdown` / `reboot`, `osascript … quit` (chữ chỉ để hiện ra, như `display notification "restart xong"`, thì không tính), dừng chính hog.

Nằm trong script, `eval`, hàm hay sau `&` cũng vậy; lời từ chối nói rõ nằm trong script nào. `kill <số>` thì cho qua, trừ khi số đó là hog.

**hog hỏng thì lệnh vẫn chạy.** `hog gate` lỗi thì thoát 1 và không in gì, để lớp sau nó (nếu có) hỏi tiếp; quá 5 giây thì tự thoát, còn kẹt hẳn trong nhân thì Claude Code bỏ nó sau hạn 10 giây. Trong dòng xin lượt, mã 75 (chưa tới lượt) và 130 (bị huỷ) giữ lệnh lại; hog không còn trên máy, hay hỏng
kiểu khác, thì lệnh chạy như chưa có hog. Hai mã 137 và 143 cũng giữ lệnh lại: có người vừa tắt hog, mà mọi lệnh đang chờ cùng chạy một lúc thì đúng là kiểu sập ở mục 1. Người canh chết lúc còn chờ thì
`hog enter` mở người canh khác, tối đa ba lần; vẫn không được thì chỉ cho chạy khi máy còn dư. Người canh bị xin dừng (`SIGTERM`) lúc lệnh đang chạy thì buông lệnh ra chứ không dừng nó, và để lại phiếu cho ai canh tiếp.

**Đặt cửa** (mọi phiên Claude Code của người dùng), trong `~/.claude/settings.json`:

```json
{ "hooks": { "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "\"$HOME/.local/bin/hog-gate\"", "timeout": 20 } ] } ] } }
```

`hog-gate` (`scripts/hog-gate`, do `install.sh` đặt) đứng giữa Claude Code và `hog gate`: hỏi hog tối đa 5 giây; hog không còn, lỗi hay treo thì hỏi dòng lệnh khai ở `~/.config/hog/gate-fallback` (nếu có) tối đa 8 giây; hỏng
nữa thì cho lệnh chạy. Đừng gọi thẳng `hog gate` làm hook: với hook này mã 2 nghĩa là chặn lệnh, mà bản hog chưa có `gate` lại thoát đúng mã 2, tức là chặn mọi lệnh của mọi phiên.
Từ bản 2.1.314, `matcher` là `Bash` cũng gọi hook cho Monitor. Luật quyền kiểu `Bash(yarn test:*)` so với lệnh **sau** khi thêm dòng xin lượt.
