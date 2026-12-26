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

Phần trăm RAM của máy; đọc từ `~/.config/hog/config.json` › `queue`, thiếu khoá nào giữ mặc định khoá đó, kể cả trong `busy` và `idle` (`cpuIdlePct` của một giờ mà thiếu thì theo số chung, nếu file có ghi số chung). `busyHours` không kê `days` là mọi ngày, không kê `ranges` là cả ngày; khoảng kết thúc trước lúc bắt đầu thì qua nửa đêm. Mục `queue` viết sai (`null`, một số, một khoá sai kiểu) thì giữ mọi mặc định, và `hog run` nói ra. File hỏng thì dùng mặc định và nói ra, không bao giờ dừng.

| Khoá | Lúc máy rảnh | Lúc có người ngồi máy (`busyHours`) | Nghĩa |
| --- | --- | --- | --- |
| `budgetPct` | 60 | 25 | tổng phần các lệnh được xin cùng lúc |
| `keepFreePct` | 20 | 30 | còn trống ít nhất chừng này sau khi cho vào |
| `brakePct` | 15 | 20 | đang chạy mà thấp hơn thì có lệnh phải nhường |
| `cpuIdlePct` | 10 | như số chung | CPU rảnh ít hơn thì lệnh mới chờ (lệnh gấp thì không) |

**macOS báo "căng" (mức 2) thì chừa thêm 10 %**, chứ không chặn ai: đo 252 mẫu trên máy 16 GB thì nó báo từ khoảng 47 % trống trở xuống (dưới 43 % hầu như luôn báo, trên 50 % không bao giờ), và báo suốt thời gian một máy ảo đang mở. Trước đây đó là lý do
chặn mọi lệnh, nên có lúc cả hàng đứng tám phút với 45 % RAM trống. Lệnh đã đứng đầu hơn một phút (mục 5) cũng chừa thêm như vậy; lệnh chỉ cần RAM trống thật thì không. Không đo được mức trống thì lời báo đó là thứ duy nhất để dựa vào, nên vẫn chặn.

Chung: `defaultRamGb` 3 · `cpuIdlePct` 25 (cũng là mức khi có lệnh cần máy êm, mục 5) · `minDiskGb` 8 · `stuckMinutes` 10 · `unattended` là danh sách thư mục của những phiên tự làm việc, giờ có người thì đứng sau (mục 5), mặc định trống · `awayHours` là lúc không ai ngồi máy (mục 5), mặc định không có · `keepAwake` là giữ máy thức khi còn lệnh (mục 9), mặc định `true`. **Phanh không bao giờ dưới 15** dù file ghi gì: đã có máy 16 GB sập khi mức này là 12.

## 4. Sổ phiếu: không có máy chủ để mà sập

Mỗi lệnh là một file `<pid>.json` trong một thư mục chung của người dùng (`/tmp/hog-queue-<uid>`, đổi bằng `HOG_QUEUE_DIR`). Mọi `hog run` đọc cùng thư mục, áp cùng một luật nên tự ra cùng kết quả.

- Phiếu chết theo tiến trình giữ nó; `/tmp` sạch sau khi khởi động lại. Ghi ra file phụ rồi đổi tên ⇒ không ai đọc phải phiếu viết dở.
- **Mỗi lúc một lệnh xét lượt** (đọc mọi phiếu, quyết, ghi phiếu của mình: vài mili giây). Nhân giữ khoá hộ trên file `deciding`, nên người giữ chết kiểu gì thì khoá cũng nhả ngay. Người giữ còn sống mà đứng yên quá 6 giây (bị `Ctrl-Z`, máy đang tràn RAM) thì người chờ thay vào đó một file
  mới đã khoá sẵn. Người cũ tỉnh lại thì so file một lần nữa **ngay trước khi ghi phiếu**, và một lần nữa **ngay sau khi ghi**: không còn là của mình thì bỏ quyết định (rút lại phiếu vừa ghi), xét lại trên số mới. Chỉ so lúc lấy khoá là chưa đủ: hai lệnh cùng quyết trên số cũ là cùng vào. So trước khi ghi cũng chưa đủ: máy tràn RAM thì chính lượt ghi là chỗ dễ đứng nhất. 6 giây đó đo bằng đồng hồ đứng yên khi máy ngủ, nếu không thì lúc máy
  tỉnh dậy ai cũng thấy người khác đang treo. Bên trong vẫn giữ thư mục `lock` như trước, cho hog bản cũ và công cụ khác cùng hàng: chúng chỉ biết thư mục đó và lấy nó của người đứng quá 5 giây, nên mất một trong hai là mất cả hai. Ở chỗ `deciding` hay `lock` mà là thứ khác (thư mục, liên kết, đường ống, file không có quyền; `lock` là file hay có đồ bên trong) thì không ai vào được nữa, nên nó bị đẩy sang tên khác.
- Khuôn phiếu là **hợp đồng với công cụ khác** cùng xếp hàng trên máy: `id, state, rank, at, ram, alone, name, where, beat, since, used, peak, why`; thời gian là mili giây, dung lượng là GB, trường lạ
  thì bỏ qua. `front` (không bắt buộc) là lúc bắt đầu đứng đầu hàng mà chưa vào được. `untilAway` (không bắt buộc) là lệnh để dành cho lúc không ai ngồi máy: còn `waiting` nhưng không đứng trong hàng nào (mục 5). `calm` và `asksCalm` (không bắt buộc) là lệnh đang chạy cần máy êm: hog thấy vậy, và người gọi nói vậy (mục 5). `elsewhere` (không bắt buộc) là GB mà máy ảo do lệnh đó mở đang giữ (mục 5). `lineOnly` và `dueAt` (không bắt buộc) là lệnh đang chờ mà hạng chỉ là chỗ đứng trong hàng, và lúc nó tới lượt trong nhóm đứng sau (mục 5). `mayBeFelt` (không bắt buộc) là lệnh đang chạy mà người ngồi máy có thể thấy ì vì nó: luật ở mục 5 đã xét xong, thứ bên trong khỏi hỏi lại. `project`, `tool` và `unattended` (không bắt buộc) là để người đọc hàng gọi tên lệnh: nó làm cho dự án nào, chạy công cụ gì, và có phải của một phiên tự chạy không (`false` là của người ngồi máy; không ghi là bên ghi phiếu không phân biệt). Ghi một lần lúc tạo phiếu, vì tìm dự án phải nhìn ổ đĩa còn bên vẽ hàng mỗi giây thì không được; `hog run --project <tên>` nói thẳng, không nói thì hog tự tìm (`JobLabel`). `frozen`, `soft`, `quick`, `over`, `quiet`, `firm`, `leaving`, `orphans` và `by` là của riêng hog; lệnh đang tạm dừng vẫn ghi `state: running` để bên kia vẫn tính phần
  của nó, `soft` là phần xin do hog đoán, `quick` là lệnh có phiên đang đứng chờ (mục 5), `over` là lệnh đang dùng quá phần đã giữ cho nó (mục 6) nên nhường trước những lệnh cùng hạng, `quiet` là lệnh lâu rồi không dùng CPU nên không giữ chỗ nào, `firm` là lệnh đang giữ gì đó ở ngoài máy nên nhường sau cùng, `leaving` là lúc hog bắt đầu dừng hẳn nó (mục 6), `orphans` là những tiến trình của lệnh mà cha đã thoát (không ai nhìn cây mà đoán được chúng của ai), `by: keeper` là lệnh phần nền đang
  canh hộ.
- `root` là gốc cây của lệnh, `held` là mọi tiến trình đang bị giữ lại lúc tạm dừng (PID + giờ khởi chạy). `held` ghi ra đĩa **trước** khi gửi `SIGSTOP`, chờ đĩa tối đa 30 ms: người canh có chết
  thì ai nhận lại phiếu cũng biết phải cho cái gì chạy tiếp; phòng khi 30 ms đó không đủ, người nhận đánh thức cả cây dưới `root` chứ không chỉ `held`. Chính người nhận cũng có thể bị giết giữa chừng (hook bị giết sau 5 giây): phiếu đang nhận mang tên `.<pid>.claimed`, quá 5 giây thì người đọc sau trả
  về tên cũ và nhận lại từ đầu. `beside` là chương trình không thuộc lệnh mà phải đứng một chút lúc dừng hẳn: cũng được đánh thức như vậy, nhưng không bao giờ bị nhận nhầm là lệnh. `root` phải là tiến trình còn sống: gốc xong mà việc nó mở còn chạy thì người canh đổi `root` sang một tiến trình còn sống trong cây.
- Phiếu mà `beat` cũ quá 20 giây (bình thường ghi lại mỗi 1–2 giây) là của một tiến trình đang bị dừng hay treo, vd bấm Ctrl-Z trong terminal: nó giữ chỗ trong sổ, phần RAM vẫn được tính, nhưng không giữ chân ai. Đang
  chờ thì lệnh sau vào trước; đang tạm dừng thì lệnh khác vẫn chạy tiếp, lệnh mới vẫn vào; tới lượt nhường thì bỏ qua nó. Tỉnh lại thì về đúng chỗ cũ. Lệnh đang bị cho nghỉ mà người canh treo quá hai phút thì ai đọc phiếu cũng đánh thức nó.
- `<pid>.cancel` là lời xin dừng: tiến trình giữ phiếu tự thấy, tự dọn cây của mình. File trống là "dừng, dù đang làm gì". Trong file có thể có `{"seen":"waiting"}`: người xin thấy lệnh còn đang chờ và chỉ muốn bỏ nó khỏi
  hàng ("Bỏ khỏi queue" trong menu, không hỏi lại). Lệnh đã kịp vào chạy thì không dừng, và ghi `stays` (mili giây) vào phiếu để người xin biết. Bản hog cũ và công cụ khác chỉ xem file có hay không, nên với chúng đó vẫn là lời xin dừng như trước. `<pid>.first` xin lên đầu hàng và chạy ngay khi có đủ RAM trống thật (người bấm), `<pid>.ahead` chỉ xin lên đầu hàng (một phiên tự làm việc), `<pid>.resume` xin chạy tiếp ngay. `behind` là đồng hồ chung của những lệnh đứng sau (mục 5).
- `off` là công tắc tạm ngưng điều phối, tự hết hạn: lệnh mới chạy thẳng, cửa ở mục 11 chỉ còn từ chối những lệnh dừng quá rộng, không ai bị dừng. Lệnh đang chờ thì ra **lần lượt**, cách nhau 5 giây: cả hàng ùa ra trong một giây đúng là
  kiểu sập cộng dồn ở mục 1. Còn lại đúng một cái phanh: máy sắp cạn hẳn RAM (dưới 2/3 mức phanh) thì vẫn tạm dừng, vì người tắt điều phối không hề muốn máy sập.
- Lời xin (`.cancel`, `.first`, `.resume`) chỉ ghi khi phiếu còn đó, và lệnh mới xoá lời xin cũ mang đúng số của mình trước khi vào hàng: số tiến trình được dùng lại, lệnh sau không được chịu lời xin dành cho lệnh
  trước. Hai lệnh cùng được đưa lên đầu thì bấm sau đứng trước: hạng của chúng chính là giờ bấm (`-mili giây`), không phải "nhỏ hơn hạng nhỏ nhất đang thấy", vì hai lệnh bấm sát nhau đều chưa thấy hạng mới của nhau và cùng nhận một hạng. Của một phiên thì tính bằng giây, nên lúc nào cũng đứng sau lệnh người bấm.
- Nhật ký `~/.local/state/hog/queue.jsonl` sống qua lần khởi động lại ⇒ máy sập thì biết lúc đó đang chạy gì. Ngoài `start`, `end`, `timeout`, `pause`, `resume`, `idle` (mục 6), `late` (nhịp nhìn trễ nhất của lệnh đó, từ 0,15 giây; `note` nói trong đó luồng canh tỉnh dậy muộn bao nhiêu, phần còn lại là chờ macOS kể tên tiến trình), `adopt` (mục 9) còn có ba dòng của cửa (mục 11): `light` là
  người gọi nói "nhẹ thôi" và được tin, `leave` là máy ảo được bật ngay vì người gọi nói có lý do (mục 5), `blocked` là một lệnh dừng quá rộng bị từ chối (tên lệnh đã che thứ bí mật, kèm lý do). Dòng `end` và `pause` có `why` khi hog là bên quyết: `cancelled`, `share` (vượt phần đã xin
  trên máy không đo được RAM trống), `burst` (phình như điên mà máy không đủ chỗ cho nó phình nữa), `size` (một tiến trình giữ nhiều hơn cả RAM của máy, mục 6), `memory`, `paused` (nghỉ quá lâu), `signal`; `note` là cùng lý do viết thành lời cho bên gọi, app thì tự đặt câu cho người đọc từ `why`. `stray` là lệnh do phần nền canh (mục 9): không ai nói được lý do cho phiên của nó, nên app không viết "Claude đã được báo". Dòng `pause` cũng có `why`: `memory` là máy thiếu RAM, `burst` là nó vừa phình rất nhanh (máy có thể còn rộng, nên app không báo cho người). Dòng `start` và `timeout` có `waits`: đã chờ vì gì, bao nhiêu
  giây mỗi loại. Chỉ nhìn vào đó mới biết hàng đang cẩn thận quá mức ở chỗ nào. Dòng `start` có `why: leave` là lệnh đáng ra phải để dành cho lúc không ai ngồi máy, `note` là lý do nó được chạy ngay (`asked: …`, `no build: …`, mục 5). Dòng `start` có `idle`: CPU rảnh bao nhiêu phần trăm lúc lệnh được vào cạnh lệnh khác. Cứ nửa phút lại có một lệnh vào, nên đó cũng là đường CPU của cả đêm.

## 5. Vào lượt

Đúng thứ tự đến, trừ lệnh có phiên đang đứng chờ (`quick`, bên dưới); `--urgent` đứng trước, `--yield` đứng sau. Nhường thì nhường 15 phút, rồi xếp như lệnh thường theo giờ vào hàng: trên một máy luôn đầy việc, 95 % lệnh thường vào được trong 9 phút, còn lệnh nhường thì đã có lệnh chờ hết một giờ mà chưa chạy. Vào chạy rồi nó vẫn là
lệnh nhường, thiếu RAM thì nhường trước. Lệnh đầu hàng vào khi:

```text
trống đo được − mức chừa − (phần các lệnh đang chạy đã xin mà chưa dùng) ≥ phần lệnh này xin
```

và tổng phần đã xin không quá `budgetPct`, ổ còn đủ chỗ, macOS không báo cạn (mức 4), CPU còn rảnh (lệnh đầu tiên thì không xét CPU). Không đo được RAM trống ⇒ mỗi lúc một lệnh, không kẹt.
Lệnh đang tạm dừng đi trước mọi lệnh mới. Gọi `hog run` bên trong một `hog run` thì chạy thẳng: phần của lệnh ngoài đã tính cho cả cây.

**Cổng mạng tạm** (`PortUse`): đầu gần của mỗi kết nối chiếm một trong 16.384 số, và còn giữ số đó nửa phút sau khi đóng. Bài thử tải mở kết nối mới cho từng lời gọi thì chưa tới một phút là hết, và khi đó không chương trình nào của máy nối được đi đâu, kể cả tới chính nó. Thứ hỏng lại nằm ở nơi khác: hai lần trong một ngày, bài thử của các
phiên khác đỏ với `EADDRNOTAVAIL` mà mã chẳng sai gì. Nên từ ba phần tư số cổng bị giữ thì không lệnh nào vào thêm, tối đa 3 phút (thủ phạm có thể là chương trình ngoài hàng, không ai tắt); lệnh gây ra được nghe ngay từ hog, một lần; `hog queue`, menu và sổ (`ports`) nói bao nhiêu và do ai. Lệnh đang chạy thì để yên: thả cổng ra chỉ có thời gian làm được.
Mỗi giây phần nền đọc một con số của nhân (`pcbcount`, bình thường khoảng một nghìn; kết nối đã đóng vẫn được đếm một lúc). Quá 9.000 mới đo kỹ, trên luồng riêng: xin thử 256 số bất kỳ trong khoảng đó rồi trả lại ngay, số nào đang bị giữ thì không xin được. Đo so với danh sách thật: 300 cổng vừa đóng nhận ra đủ 300, 300 cổng trống không nhầm cổng nào. Xin cho cả IPv4 lẫn IPv6 cùng lúc: `localhost` có thể đi đường nào cũng được. Số đo cũ hơn 15 giây thì bỏ, vì nó là của đợt khác.
Không dùng `netstat`: macOS chỉ cho chương trình của nó đọc danh sách kết nối, và `netstat` do một chương trình tự ký gọi lên thì in ra rỗng, mã thoát vẫn 0. Thủ phạm là lệnh trong hàng (tính cả mọi thứ nó chạy), hay chương trình, có nhiều kết nối mới nhất qua mười lần nhìn trong một phần năm giây, mỗi kết nối từ một số khác nhau; bên nhận cũng có ngần ấy kết nối nhưng cùng một số. Nhìn nhiều lần thì thấy cả thứ mở rồi đóng từng kết nối một, hay một vòng lặp gọi `curl`.
Lệnh mà người ngồi máy bấm cho chạy ngay thì vẫn vào: họ có thể biết nó không cần mạng.

**CPU thì khác RAM:** thiếu RAM là máy sập, thiếu CPU chỉ là chậm. Mọi lệnh của hàng đã tự lùi sau việc của người ngồi máy (`nice` 10, giờ có người thì 15), nên giờ máy rảnh chỉ cần còn 10 % là cho thêm lệnh. Lệnh gấp không chờ CPU, và lùi ít hơn 5 bậc
để được chia trước các lệnh khác. Ca thật: một lệnh gấp đứng đầu hàng, RAM thừa, mà phải chờ vì CPU chỉ rảnh 10 %, trong khi thứ dùng CPU toàn là lệnh của hàng. Một phần tư thời gian chờ của giờ đầu tiên chạy thật là như vậy.
Mọi thứ đang chạy đều đã quá nửa giờ thì không ai sắp trả CPU lại: lệnh đứng đầu hàng chỉ đợi 3 phút cho một lúc rảnh hơn, rồi vào.

**Lệnh cần máy êm** (`calm`): thử trên máy ảo hay điện thoại (Maestro, `xcodebuild test`, Playwright…), đo giờ (`hyperfine`, `xctrace`…). Với chúng thì chậm là hỏng: cú chạm tới trễ, bộ test chờ quá hạn và báo đỏ, mà mã chẳng sai gì. Chúng lại hay
kéo dài hàng giờ, nên không thể bắt cả hàng đứng chờ (muốn vậy thì đã có `--alone`). Khi có một lệnh như thế đang chạy:

- cạnh nó luôn có chỗ cho **một** lệnh khác, theo mức CPU của giờ đó. Phiên đó đã mở quá nửa giờ thì không ai trả CPU lại: lệnh đứng đầu hàng đợi tổng cộng 3 phút
  rồi vào, CPU ra sao cũng vậy, nhưng cạnh lượt thử thì chỉ tới lệnh thứ hai (lượt thử khác, lệnh đã ở đó lâu đều tính; máy chủ do phần nền canh thì không). Từ lệnh thứ hai thì CPU phải còn rảnh từ 25 %, giờ nào cũng vậy, và lệnh trước phải vào được 6 giây rồi (nó chưa kịp làm gì thì số đo CPU chưa nói gì, và bốn lệnh sẽ cùng ùa vào). Nhờ thế hàng không bao giờ
  đứng yên, mà lượt thử cũng không bị vây: hai lần báo đỏ oan đã thấy đều là lúc có ba lệnh khác chạy cùng. Lệnh đã ở đó quá nửa giờ thì không chiếm chỗ ấy nữa. Luật "không làm lệnh đứng đầu đợi thêm" bên dưới không tính tới chỗ này: lệnh nhỏ chen vào thì lệnh lớn vẫn có thể phải đợi CPU;
- lệnh vào cạnh nó chạy ở `nice` lùi thêm 5 bậc. Lệnh gấp vẫn không phải chờ CPU, nhưng cũng lùi thêm như vậy;
- 25 % ở đây là **trung bình ít nhất 3 giây**. Trước đây hog đo nửa giây rồi quyết: trên một máy rảnh trung bình 18 %, 17 trong 40 nhịp nửa giây đọc ra từ 25 % trở lên, nên cứ hỏi vài lần là lọt. Không có lệnh nào cần êm thì tính từ lần
  nhìn trước (chừng hai giây): một lệnh vừa xong thì lệnh đang chờ CPU phải thấy ngay. Đo xong thì đọc lại RAM rồi mới quyết: trong mấy giây đó có thể đã có thứ khác lấy mất chỗ.

Bản nháp đầu của luật này bắt mọi lệnh chờ CPU rảnh 25 %, và chỉ cho lệnh đứng đầu hàng thôi chờ sau 10 phút. Người soát tìm ra hai chỗ kẹt: agent phụ chỉ chờ được 9,5 phút rồi gọi lại từ đầu, nên không bao giờ tới lượt; và khi lệnh đứng đầu kẹt vì RAM thì
những lệnh nhỏ sau nó không có đồng hồ nào cả.

hog tự nhận ra bằng chính các tiến trình đang chạy trong cây của lệnh (danh sách là dữ liệu: `Resources/calm/*.json`, thêm hoặc sửa ở `~/.config/hog/calm.d/`), không bằng câu lệnh: một phiên máy ảo thường là một script ngồi đợi rồi chạy từng file người ta thả vào,
đọc trước thì không thấy gì. Thử xong một file rồi hai phút sau mới thôi cần êm, để không ai chen vào giữa hai file. Đứng yên lâu (mục 6) thì cũng thôi. Thứ để mở cả ngày cho người bấm (`cypress open`, `playwright --ui`, `maestro studio`) không nằm trong danh sách.
`--calm` là người gọi nói trước cho cả lệnh, từ đầu tới cuối (`asksCalm` trong phiếu, còn nguyên khi phần nền canh hộ); khi đó chính nó cũng lùi ít hơn 5 bậc.

**Có phiên đang đứng chờ thì đi trước** (`quick`). Lệnh đi qua cửa (mục 11) mà phiên gọi rồi đứng đợi kết quả thì khác lệnh chạy nền: nó thường rất ngắn, và trong lúc nó xếp hàng thì cả phiên không làm được gì. Sổ của năm giờ có 46 lệnh như vậy: nửa số xong trong 6 giây, cả nhóm chỉ là một
phần hai mươi thời gian chạy của hàng, 42 lệnh dùng không tới 1 GB trong khi hog đoán trung bình 2,9; vậy mà mỗi lệnh chờ trung bình 72 giây, và có lệnh chờ hết giờ. Ba luật cho chúng:

- **Đứng trước** những lệnh cùng hạng tới sớm hơn nó không quá 3 phút (`headStartMs`, bằng thời gian ai vừa cũng chen được lệnh đứng đầu). Lệnh nào đã chờ đủ 3 phút thì đứng trước mọi lệnh như thế tới sau đó. Bản nháp cho 10 phút, và người soát tính ra ngay ca hỏng: lệnh của agent phụ chỉ chờ được 9,5 phút rồi xin lại từ đầu, nên không bao giờ đủ tuổi để thôi bị vượt.
- **Không chờ CPU**, mỗi lúc một lệnh: đang có một lệnh như thế chạy thì lệnh sau chờ như mọi lệnh, nên lệnh hoá ra chạy lâu cũng không dồn đống. Nhiều lệnh tới cùng một lúc thì mỗi lệnh đều thấy chưa ai chạy: trong khoá, đọc lại phiếu xong mà nay phải xét CPU thì đo rồi mới quyết. Cạnh lệnh cần máy êm thì không áp (thử màn hình mà thiếu CPU là báo đỏ oan), và có lệnh thường đứng trước cũng vậy: lệnh đó có khi đang chờ chính CPU, và cứ có lệnh mới lách qua thì nó chờ mãi.
- **Vào ngay với phần RAM đang có** khi không phải chờ CPU, như lệnh của người ngồi máy bên dưới: dùng tới năm phần sáu mức đoán mà máy vẫn trên phanh thì khỏi đợi cho đủ cả mức đoán.

Không tính là đứng chờ: lệnh chạy nền (tự gọi vậy, hay phiên chính hết chỗ nên cửa chuyển xuống nền và bảo làm việc khác), lệnh dựng app, và loại lệnh mà lượt ở giữa trong năm lượt gần nhất chạy quá 60 giây (cùng chỗ, không có thì cùng dự án; lượt báo lỗi chỉ kể khi chính nó đã chạy quá 60 giây: bộ thử nào lượt nào cũng đỏ sau tám phút thì lần nào cũng phải chờ tám phút). `hog run` không nhận cờ này: ai cũng tự nói được thì lệnh nào cũng thành đi trước. Phát lại 350 lệnh thật của một ngày qua luật cũ và mới, máy có 1, 2 rồi 3 nhân bị chương trình
ngoài hàng chiếm: tổng thời gian chờ giảm 18, 12 và 19 %; lệnh đi qua cửa từ 62, 106, 235 giây còn 16, 38, 70; lệnh xin từ 5 GB chờ trung bình từ 96, 225, 351 giây còn 56, 171, 221, lâu nhất vẫn như cũ. Cho đi trước 10 phút thì bớt thêm được 3 tới 6 %, không đáng để có ca chờ mãi ở trên. Đã thử và bỏ: để lệnh nhỏ chen lệnh đứng đầu 6 hay 10 phút thay vì 3 (không đổi gì); chỉ giữ chỗ theo đỉnh của 2–3 phút gần nhất
(bớt 3 tới 14 % khi RAM là thứ thiếu, nhưng mẫu ghi thật có lệnh dùng 0,5 GB suốt mấy phút rồi vọt lên 3,9).

**Phiên tự làm việc thì đứng sau người ngồi máy** (`unattended`). Phiên Claude mở trong một thư mục khai ở đó, hay dưới nó, làm việc một mình, không ai ngồi đợi. Trong `busyHours`, lệnh của mọi phiên khác và lệnh người gõ tay được ưu tiên hơn lệnh của nó:

- **Trong hàng:** hạng cộng thêm 3, nên đứng sau mọi lệnh khác; giữa chúng với nhau thì thứ tự như cũ. Hạng nằm trong phiếu, công cụ nào đọc hàng cũng thấy một thứ tự. Không lệnh nào đang chạy bị dừng **để lấy chỗ** cho lệnh khác vào; nhưng lệnh vào theo luật kế thì có khi làm máy thiếu RAM về sau, và khi đó lệnh của phiên tự làm việc nhường trước.
- **Lệnh của người khác chỉ cần RAM trống thật:** mức trống trừ mức chừa. Không tính phần của hàng (`budgetPct`), không chờ CPU, và không tính phần mà lệnh của phiên tự làm việc đã xin nhưng chưa dùng tới. Ca thật: một lệnh xin 1 GB đứng số 1 suốt 37 giây trên máy còn
  trống 9 GB, vì hai lệnh khác đã xin mà mới dùng 0,1 GB. Chúng có lấy phần đó thật và máy thiếu RAM thì chính chúng nhường trước (mục 6). Phần xin do hog đoán mà chỗ thật ít hơn thì vào luôn với chỗ đang có (từ 1 GB), miễn là lệnh có dùng tới năm phần sáu mức đoán thì
  máy vẫn trên phanh: đoán 3 GB thì cần 1 GB chỗ thật, đoán 6 GB thì cần 3,4. Năm phần sáu vì mức đoán chính là đỉnh các lần trước nhân 1,2 (mục 11): lệnh nào ổn định thì luôn dùng đúng chừng ấy. Trên 34 lệnh thật, đỉnh ở giữa chỉ bằng 45 % mức đoán, ba phần tư số lệnh dưới 75 %, và lệnh nào hog đoán trên 2 GB cũng dưới 83 %. Mô phỏng bằng chính các lệnh đó, 18 giờ mỗi cách: bắt chờ cho đủ cả mức đoán thì lệnh của người
  ngồi máy đợi lâu gần gấp đôi (trung bình 32 giây thay vì 18) mà số lệnh bị dừng vẫn như nhau, một tới ba trên khoảng một nghìn.
- **Không chen qua.** Luật "ai vừa cũng chen được trong 3 phút đầu" ở dưới không áp cho lệnh của phiên tự làm việc khi người đứng trước là lệnh của phiên khác: chỉ được chen khi lệnh kia không phải đợi thêm.
- **Không chờ mãi.** Cứ 10 phút, lệnh chờ lâu nhất trong nhóm đứng sau có một **lượt**: nó về lại hạng của mình, và trong 3 phút chỗ nào trả ra cũng được giữ cho nó, lệnh khác chỉ chen được khi nó không phải đợi thêm. Chưa vào được thì nó lại đứng sau, và lượt kế là của lệnh lâu hơn chưa có lượt. Nhờ vậy
  thỉnh thoảng luôn có một lệnh của chúng vào, không cả loạt cùng lúc, mà người ngồi máy không phải đợi một lệnh như thế quá 3 phút. Đồng hồ là của chung cả nhóm (file `behind` trong thư mục hàng, hai mốc mili giây: từ lúc nào chưa ai có lượt, và lần cuối lệnh kế tiếp báo mình còn đó; quá 5 phút không ai
  báo thì tính lại). Đồng hồ riêng từng lệnh thì agent phụ không bao giờ tới lượt: nó chờ 9,5 phút, bỏ cuộc, rồi xin lại từ đầu. Lượt cũng không phải của lệnh đứng đầu nhóm: một lệnh gấp nhỏ cứ vài phút lại tới rồi vào ngay thì lần nào cũng lấy mất lượt. Lệnh đã có lượt thì đợi lượt sau tính từ lúc người khác có thể có lượt (`dueAt` + 10 phút): không thì cạnh một lệnh không bao giờ vào được, lệnh của agent phụ lúc nào cũng là lệnh trẻ hơn, và không bao giờ có lượt.
- **Lượt chỉ là chỗ đứng** (`lineOnly`). Lệnh đang có lượt vẫn phải đủ chỗ như mọi lệnh cùng nhóm: tính cả phần của hàng, và phần mà *mọi* lệnh đang chạy đã xin. Riêng CPU thì nó không chờ: nơi lệnh khác tới liên tục thì CPU không bao giờ rảnh, không ai phải đợi sau nó vì chuyện đó, và lượt nào cũng trôi qua vô ích (mô phỏng: bốn lệnh nhường chờ 221–230 phút thay vì 10–40). Nó chạy ở mức ưu tiên thấp nhất nên không lấn ai. Bản nháp cho nó chỉ cần RAM trống thật như lệnh của người khác, và người soát chạy ra được ngay: bốn lệnh cùng chờ quá lượt, mỗi lệnh 2,4 GB, máy vừa có
  3,2 GB thì cả bốn vào trong 1,2 giây, máy còn trống 15 %, hai lệnh bị dừng hẳn.
- **Lúc chạy thì vẫn là hạng đứng sau**, và ở `nice` lùi thêm 5 bậc: thiếu CPU thì lệnh của phiên khác được chia trước, thiếu RAM thì chúng nhường trước. Hạng của lệnh đang chạy đi theo giờ: người ngồi vào máy lúc nó chạy dở thì từ đó nó cũng đứng sau.
- **Phanh của lệnh được đi trước là phanh của giờ máy rảnh.** Giờ có người, phanh ở 20 % là để lệnh của phiên tự làm việc nhường sớm; lệnh của người ngồi máy chỉ nhường ở 15 %. Nếu cùng 20 % thì lúc 08:00, máy đứng ở 17 % vì những lệnh vào từ trước với phanh 15 %, chính lệnh của người vừa ngồi xuống bị dừng.

Lệnh thuộc phiên nào: đi ngược từ tiến trình hỏi lượt lên tới `claude`, đọc thư mục làm việc của nó. Thư mục đó là chỗ phiên được mở, lệnh có `cd` đi đâu cũng vậy. `claude` không còn ở trên nữa (`nohup … &`) thì theo biến `CLAUDE_PID`, rồi tới thư mục của chính lệnh nếu
nó có `CLAUDECODE`. Người gõ tay thì không thuộc phiên nào.

Đo trước khi viết: phát lại các lệnh thật của một buổi sáng, một nửa lệnh của phiên tự làm việc do agent phụ gọi, máy tám nhân. Thời gian chờ trung bình của lệnh thuộc phiên khác:

| Tải của phiên tự làm việc | Trước đây | Đứng sau, không chen qua | Thêm "chỉ cần RAM trống thật" |
| --- | --- | --- | --- |
| như thật | 13 giây | 11 | 7 |
| gấp ba | 392 giây | 50 | 22 |

Cả hàng vẫn xong cùng lúc (84 phút). Đã thử và bỏ: "ai chờ quá 10 phút cũng về hạng của mình" thì lúc đông cả loạt cùng về một lúc và lệnh của phiên khác lại chờ năm phút; chừa hẳn 10 % RAM cho lệnh của phiên khác thì chờ bớt được 6 giây mà cả hàng xong muộn 7 phút.

**Người bấm "Chạy trước", hay "Chạy ngay" với lệnh đang đứng số 1,** thì lệnh đó lên đầu hàng và cũng chỉ cần RAM trống thật như trên, giờ nào cũng vậy. Một phiên tự làm việc gọi `hog queue first` thì lệnh chỉ lên đầu hàng (`lineOnly`): cho vào mà bỏ qua phần của các lệnh khác là việc của người ngồi máy. Chỗ đó cũng chỉ giữ được ba phút như mọi lượt, luôn đứng sau
lệnh người đã bấm, và giờ có người thì phiên không đẩy được lệnh không phải của mình: lệnh ấy vốn đã đứng trước.

**Dựng app và bật máy ảo thì để lúc không ai ngồi máy** (`awayHours`). Đo một buổi trưa bằng một luồng cùng mức ưu tiên với giao diện: 56 trong 58 lần nó tỉnh trễ rơi vào lúc máy ảo iOS đang mở, dù máy ảo chỉ mở 41 % thời gian; hai cú nặng nhất, 0,9 và 0,24 giây, đều ở giây thứ 26–38 sau lệnh bật, khi
hai trăm tiến trình của nó cùng thức dậy ngoài mọi hàng chờ. CPU kín 93 % vì một lượt test của hàng thì chỉ trễ trung bình 3 mili giây. Vậy thứ làm người ngồi máy thấy ì không phải là máy bận, mà là loại việc này:

- **Lệnh nào:** `disturbs` trong `Resources/queue/*.json`, một mẫu so với đối số của chương trình: `xcodebuild`, `gradlew assemble…`, `expo run:ios`, `expo start --ios`, `eas build --local`, `flutter build`, `fastlane`, `simctl boot`, mở Simulator, `emulator -avd`. Test, lint, đóng gói (`expo export`), `xcodebuild clean` thì không.
- **Nằm đâu cũng thấy:** trong script được gọi, trong `scripts` của `package.json` dù tên script đã đủ nói là nặng (`yarn build:ios`), và **trong lệnh đã qua hàng** (`hog run -- bash x.sh` mà `x.sh` lại gọi `hog run -- xcodebuild`): cả lệnh ngoài có một lượt thì lệnh trong chạy thẳng, nên phải giữ từ ngoài. Một dòng có
  phần dựng app cạnh phần khác (`yarn jest && hog run -- xcodebuild`) thì cả dòng để dành. Hàm mà không ai gọi thì chỉ đáng một lượt chờ, không ai bị giữ mấy tiếng vì một phỏng đoán.
- **Chỗ hog không đọc được** (`make`, chương trình Python hay Node tự gọi `xcodebuild`) thì cửa không biết trước. Thứ bên trong mà gọi `hog run -- xcodebuild` thì chính lần gọi đó thấy: lượt đang chạy không nói trước, đang có người, vậy là không chạy (mã 75) và nói rõ phải gọi lại cả lệnh ngoài với `--when-away`.
- **Của ai:** phiên tự làm việc (`unattended`). Lệnh của phiên khác và người gõ tay chạy như thường, kể cả máy ảo. Máy ảo đang mở sẵn thì "bật" lần nữa không phải là bật.
- **Tới lúc nào:** theo đồng hồ, và bàn phím, chuột, trackpad đã im `idleMinutes` phút (nhân đếm sẵn, không cần quyền gì). Ngày không kê trong `days` thì chỉ xét bàn phím và chuột. Không đo được thì theo đồng hồ. Máy gập lại cứ mười lăm phút tự thức vài giây: khoảng im không bao giờ tính dài hơn lúc máy thức (`kern.waketime`), không thì lệnh vào đúng mấy giây đó rồi đứng hình tới khi người mở máy. Người về giữa chừng thì lệnh đang chạy không bị dừng, chỉ không có lệnh mới vào.
- **Trong lúc đó nó không đứng trong hàng nào** (`untilAway`): không chắn ai, không lấy lượt của ai, và chừng ấy không tính là đã chờ (`--wait`). Tới lúc thì nó vào đúng chỗ của giờ nó tới.
- **Phiên biết ngay**, không phải vài giờ sau: cửa ở mục 11 trả lời lúc gọi, và dòng đầu của `hog run` nói giờ nó tự chạy.
- **Người ngồi máy muốn ngay thì chạy ngay:** `--asked "<lời họ nói>"`, `export HOG_ASKED="…"`, hay nút "Chạy trước" trong menu. Nói một lần, ở đâu trong dòng cũng được, thì tính cho cả phần còn lại của dòng. Lời phải là lời: từ hai chữ trở lên ("chạy đi" là đủ), không kể chỗ trống trong câu mẫu của hog và biến mà hog không biết giá trị; biến có đó mà chưa nói gì (`HOG_ASKED=yes`) thì câu trả lời chỉ thẳng ra, không thì phiên gọi lại y như cũ. Lời đó tính cho cả những thứ bên trong mà hog không đọc được, và đi trước lời khác trong cùng dòng. Nó vào nhật ký, và
  menu báo ngay cho người ngồi máy: phiên nào vừa chạy gì vì nói rằng họ đã bảo.
- **Script có đoạn dựng app mà lượt này không chạy tới:** hog đọc chữ chứ không tính điều kiện, nên phải nói: `--no-build "<vì sao>"`, `export HOG_NO_BUILD="…"`. Cũng vào nhật ký. Không áp cho lệnh dựng app viết ngay trong dòng, ở cửa cũng như ở `hog run`, và cửa nói thẳng ra như vậy. Nó cũng không làm một lệnh `--when-away` chạy sớm hơn.
  Thứ bên trong mà gọi thẳng lệnh dựng (`hog run -- xcodebuild`) thì lời đó là sai: lần gọi ấy vẫn không chạy (mã 75). Đặt trong biến thì lệnh con nào cũng nghe thấy: `hog run -- bash app.sh` bên trong được tin, và có dòng riêng trong nhật ký. Hai biến `HUB_ASKED`, `HUB_NO_BUILD` của vỏ bọc `./hub heavy` có cùng nghĩa; tên khác (`LAST_ASKED`) là biến riêng của ai đó.
- `--when-away` thì ai cũng dùng được, cho bất cứ lệnh nào không gấp; cửa tự cho nó chạy nền. Gõ ngay trong dòng lệnh thì tính cả khi đứng sau một điều kiện: ai gõ là nói về đúng lệnh đó.
  Trong script thì chỉ tính khi chắc chắn được khai. Nằm sau một điều kiện (`[ … ] &&`, `||`, `if`, nhánh `case`, vòng `while`), hoặc ở đâu cũng vậy mà tới từ biến do một điều kiện đặt cờ vào, thì cửa không tính cờ đó và chính lần gọi đó tự chờ lúc chạy (thứ bên trong mà dựng app thì vẫn bị giữ theo luật ở trên); đang ở
  trong một lượt không báo trước thì nó không chạy gì, trả mã 75 kèm cách gọi lại (phần đứng trước nó trong lượt đó đã chạy rồi). Không thì một script bọc ngoài chỉ thêm cờ khi được bảo sẽ kéo mọi lệnh đi qua nó chờ tới tối, và agent phụ gọi nó thì bị từ chối.

**Dùng máy cho hết sức mà không quá sức:**

- **Giữ chỗ theo mức dùng thật.** Phút đầu giữ đủ phần đã xin; sau đó chỉ giữ đỉnh đo được × 1,3. Lệnh thường xin thừa rất nhiều (đo thấy: xin 4 GB, mười phút chỉ dùng 0,7 GB, sáu lệnh khác đứng chờ trong
  khi máy còn trống gần 10 GB). Lệnh nào về sau phình lại thì đã có tạm dừng đỡ. Chỉ áp cho lệnh do hog canh: công cụ khác cùng hàng không biết tạm dừng nên giữ nguyên phần của nó.
- **Lệnh vừa chỗ chen qua lệnh đứng đầu đang kẹt.** Trong 3 phút đầu kể từ lúc lệnh đó lên đầu hàng thì ai vừa cũng chen được. Sau đó chỉ ai **không làm nó phải đợi thêm** mới được chen: những việc có từ trước nó xong hết thì phải đủ chỗ cho cả hai; và trong lúc chúng lần lượt xong, theo thứ tự nào cũng
  vậy, hễ lúc nào nó vào được mà không có lệnh muốn chen, thì có lệnh đó nó cũng phải vào được. Lệnh đã chen rồi thì tính là còn ở lại, nên mọi lệnh chen qua cộng lại cũng không lấy mất chỗ của nó. Việc cũ vơi dần và nó tới lượt: không lệnh nào bị bỏ đói. Tính từ lúc lên đầu chứ không từ lúc vào hàng, nếu không
  thì hàng càng đông luật này càng mất tác dụng.
- **Giữ hàng mà vô ích thì thôi giữ một lúc.** Lệnh gấp tới sau mà chạy trước, cứ lấy mất chỗ vừa trống, thì lệnh đứng đầu có giữ hàng cũng không vào được: giữ 5 phút, cho mọi người chen 3 phút, từ đó mỗi lần giữ 10 phút (ai phải chờ lâu hơn thế thì đã bỏ cuộc: agent phụ chỉ chờ được 9,5 phút). Ca thật của đêm đầu tiên: một lệnh xin 4 GB giữ hàng 17
  phút như vậy, và hai mươi lệnh nhỏ đứng sau nó trong khi máy còn trống 62 %. Chỉ tính là bị lấy mất chỗ khi bỏ các lệnh gấp đó ra thì nó vào được. Còn lại thì giữ hẳn: nhả theo giờ, hay nhả vì một lệnh gấp nhỏ tình cờ chạy ngang, thì nơi mà lệnh dài nối nhau tới, mỗi lần nhả lại
  có một lệnh lọt vào, và lệnh lớn không bao giờ tới lượt. Mô phỏng các ca này ở `QueueThroughputTests`.
- **Lệnh được người đưa lên đầu thì không ai chen**, trừ khi chờ cũng vô ích (bên dưới). Phần xin do hog đoán thì khi đó vào ngay với chỗ đang có (từ 1 GB): người bấm muốn nó chạy bây giờ, và cả hàng đang đợi sau nó.
- **Máy ảo iOS không nằm trong cây của lệnh nào.** macOS tự mở nó dưới một `launchd_sim` riêng, nên lệnh thử màn hình trông như gần không dùng gì trong phần đã xin, còn RAM thật của máy ảo thì đã trừ vào mức trống: phần xin bị giữ thêm một lần nữa. Lệnh cần máy êm thì hog đọc mỗi 3 giây xem máy ảo
  mở sau khi lệnh bắt đầu đang giữ bao nhiêu (`elsewhere` trong phiếu) và bớt đi khỏi phần để dành. Không tính vào mức dùng của lệnh: dừng lệnh thì phần đó không về. Máy ảo còn mở thì còn đọc, kể cả lúc giữa hai lượt thử.
- **Câu lý do chờ cộng trừ ra đúng số người đọc thấy:** "cần 1,0 GB, còn thiếu 1,1 GB: máy trống 9,0 GB, chừa 4,8 GB cho máy và 4,3 GB cho các lệnh đang chạy". Làm tròn xong mà thành ra đủ chỗ thì mức trống hiện thấp hơn 0,1.
- **Đáng lẽ vào được mà vẫn đứng thì không ai đợi sau nó.** Lệnh đứng trước mà vào được ngay thì giữ chỗ của nó một, hai giây. Quá 15 giây vẫn đứng đó thì nó đang theo luật khác (hog bản cũ chưa thoát, công cụ khác, cấu hình đọc từ trước), và lệnh sau vượt qua. Lệnh
  đang chờ cũng đọc lại cấu hình mỗi nửa phút.
- **Thiếu một chút thì không bắt cả hàng đợi.** Đứng đầu hàng quá một phút mà vẫn thiếu thì lệnh đó được lấn nửa khoảng giữa mức chừa và phanh (lúc máy rảnh: chừa 17,5 % thay vì 20 %). Ca thật: một lệnh
  xin 5,5 GB, máy cho được 4,7, và cả hàng đứng 8 phút sau nó trong khi thứ đang giữ phần còn lại là một phiên máy ảo sẽ mở hàng giờ. Chỉ áp cho phiếu của hog (công cụ khác không tự lấn thì không ai phải đợi nó), và không
  dùng để vượt một lệnh gấp hơn đang đứng trước. Lệnh sau cũng tính theo mức đó khi xét có phải đợi nó không: tính theo mức thường thì nó sắp vào được mà cứ bị chen.
- **Chỉ giữ chỗ khi chờ thì có ích.** Tính thử: việc trong hàng xong hết thì lệnh đó vừa chỗ không? RAM do app chiếm thì chờ bao lâu cũng vậy, nên không bắt ai chờ theo: một lệnh xin 8 GB trên máy chỉ cho
  được 4 không được khoá cả hàng, kể cả khi người bấm đưa nó lên đầu. Tính cả phần dành cho việc nặng và `--alone`, không chỉ RAM. Thế nào là sắp xong:
  lệnh chạy chưa quá nửa giờ. Lệnh còn trẻ hơn thế lúc lệnh kia lên đầu hàng, hay đã chen qua nó, thì tới một giờ: không thì nơi lệnh 40 phút nối nhau tới, cứ nửa giờ hàng lại nhả một lần và lệnh lớn chờ mãi. Riêng lệnh đang thử màn hình thì luôn chỉ nửa giờ: loại
  này mở hàng giờ thật, trong khi máy gần như trống. Còn sót, chấp nhận: lệnh dài quá một giờ nối nhau thì lệnh lớn có thể không tới lượt, và chính các lệnh dài cũng phải chờ thêm. Sổ của đêm đầu tiên: 0 trên 328 lệnh dài quá 40 phút.
- **Việc ở lại lâu không phải việc sắp xong.** Lệnh phần nền canh hộ, lệnh đang đứng yên (mục 6), và lệnh có phần xin do hog đoán đã chạy quá nửa giờ (một máy chủ để mở cả ngày) thì không chiếm phần của hàng, không giữ chân
  lệnh `--alone`, không ai chờ nó xong. RAM của nó đã nằm trong số đo.

## 6. Canh lệnh đang chạy

Cộng `phys_footprint` của cả cây (gồm phần đã nén, đã ra ổ, bộ nhớ GPU). Cây nhận bằng PID + giờ khởi chạy, giữ cả con có cha đã thoát. Chỉ dùng lời gọi hệ thống: lúc cạn RAM thì chính việc mở một
lệnh phụ là thứ bị treo.

**Nhịp:** 50 ms khi vừa chạy, phình nhanh, hoặc máy gần phanh. Còn lại thì theo chỗ trống của máy: đủ dày để một tiến trình đột ngột phình hết cỡ (đo được 13 GB/s) bị thấy trước khi nó lấy mất một phần ba chỗ còn lại,
thưa nhất là 250 ms. Trống 60 % thì khoảng 200 ms, 40 % thì 120, 30 % thì 80. Một nhịp tốn khoảng 1 ms CPU. Đo với chương trình phình 13 GB/s, trần 0,3 GB: nhịp 250 / 100 / 50 ms thì dừng được ở 1,2 / 1,1 / 0,6 GB.

**Cây gồm những ai.** Con cháu theo cha, giữ cả con có cha đã thoát. Shell của phiên Claude đứng đầu một nhóm tiến trình riêng, nên mọi thứ trong nhóm đó cũng thuộc cây: `(x &)`, hay `nohup x &` ở dòng cuối, mất
cha trước khi ai kịp nhìn. Lệnh của `hog run` chung nhóm với người gọi nên chỉ theo cha; thứ lọt ra thì phần nền nhặt (mục 9). Ba thứ mà cha đã thoát thì thuộc về người khác, không thuộc lệnh đã mở nó: app đã cài, phiên Claude, và dịch vụ cả máy dùng chung mà danh mục đã biết (Watchman, máy chủ của `adb`, `tmux`; Gradle daemon
thì không, nó làm việc cho chính bản dựng đã gọi nó). App đã cài nhận bằng đường dẫn (`Applications/X.app/Contents/MacOS/X` và các tiến trình phụ của nó), không phải mọi thứ nằm trong một gói `.app`: `python3` của Xcode là
`Python.app` ở trong `Xcode.app`, trình duyệt của bộ test và Electron của dự án cũng là `.app`, và chúng là việc của lệnh.

**Vượt phần xin không phải lý do để dừng.** Trước đây vượt 110 % là dừng hẳn. Đếm một buổi tối: 14 trên 420 lệnh bị dừng như vậy, đa số chỉ vượt 10–25 %, có lần đã chạy được bốn phút và không có lệnh nào khác đang chạy.
Mỗi lần là một lượt test phải chạy lại, và ai cũng xin dư cho chắc (đỉnh thật chỉ bằng 62 % phần xin), nên lệnh sau phải chờ. Giờ thì:

- vượt thì phần giữ cho nó nâng lên đỉnh × 1,2, để lệnh đang chờ tính đúng, và nó được chạy tiếp. Hai phút liền không cần tới nữa thì hạ về đúng phần đã xin: vọt lên một lần không được giữ chỗ của người khác hàng giờ;
- máy thiếu RAM thì trong những lệnh cùng hạng, lệnh vượt phần xin quá 10 % **nhường trước** (`over`). Phần xin do hog đoán thì tính là vượt khi nó qua mức đoán bằng cách phình như điên (bên dưới), hoặc dùng quá gấp đôi mức đoán. Người khai sát, hay chỉ
  vào sau, không phải chịu thay;
- chạy xong mà vượt thì hog nói lần sau nên xin bao nhiêu;
- chỉ hai ca vượt là dừng hẳn (mã 137). Một là máy không đo được mức trống: không còn gì khác giữ nó lại. Hai là **một tiến trình của nó giữ nhiều hơn toàn bộ RAM của máy** liền một giây (`size`), vì khi đó mức trống không nói lên được gì.
  Ca thật đêm 26/12: một bộ đóng gói nạp nhầm cả thư mục dựng, 42 GB trên máy 16 GB. macOS nén rồi đẩy ra ổ nên mức trống chưa bao giờ dưới 28 %, và sáu lần bị cho đứng vì phình nhanh thì cả sáu lần được chạy tiếp sau ba, bốn giây, trong khi
  máy tải 96 và swap lên 5,4 GB. Cỡ đó hầu như không chạy xong được. Dừng chứ không giữ đứng: phiên gọi chỉ được báo khi lệnh kết thúc, còn một lệnh đứng thì chắn cả hàng tới 15 phút. Phải liền một giây để một số đo lạc không làm ai bị oan.
  Xét **từng tiến trình** chứ không cộng cả cây: thứ nhiều tiến trình cùng đọc thì macOS tính cho từng đứa (đo: ba con chỉ đọc khối 120 MB của cha mà mỗi con bị tính 122 MB), nên tám tiến trình cùng đọc một khối dữ liệu trông như giữ gấp tám. Nhiều
  tiến trình nhỏ cộng lại mà quá RAM thì theo mức trống như cũ. Không áp cho lệnh đang làm dở ở ngoài máy và lúc điều phối đang tắt. Trong 205 lệnh của đêm đó, ngoài hai lệnh ấy thì đỉnh cả cây lớn nhất là 3,9 GB.

**Phình như điên thì cho đứng ngay**, không đợi tới lượt, không đợi mức trống tụt: đây là kiểu "một khối khổng lồ" ở mục 1. Xét bằng chính mức phình của lệnh, vì mức trống macOS báo chỉ tụt sau khi RAM của chương trình khác đã bị nén.
Lệnh phải vừa lấy thêm quá 0,5 GB, mà phần đó quá 30 % mức nó đang dùng hoặc quá nửa chỗ máy còn, rồi một trong hai điều:

- thêm một giây như **giây vừa rồi** là máy chạm phanh;
- thêm một giây ở tốc độ của **chính nhịp này** là máy cạn hẳn (tới 2/3 mức phanh). Điều này không đợi nhìn thêm cho chắc: nhịp kế có thể tới trễ, và trễ nửa giây ở 13 GB/s là 6 GB. Bản nháp đầu chỉ có điều trên, và một nhịp trễ 300 ms là đủ
  để máy 16 GB cạn sạch (mô phỏng).

Phần đã giữ sẵn cho nó thì trong phút đầu nó được lấy nhanh tuỳ ý, trừ khi nhanh hơn 5 GB/s; sau phút đầu thì lệnh khác có thể đã được vào trên phần nó chưa dùng. Đứng lại không mất gì.

Nhưng lần chạy tiếp nào của nó cũng là một lần đánh cược, nên nó chỉ được chạy tiếp khi máy **còn đủ chỗ cho một cú như vậy nữa**, tính từ mức sắp cạn. Một cú như vậy lớn cỡ nào:

- **còn trong phần nó cần** (người gọi nói, hay hog đoán, dù có khi phải vào với phần nhỏ hơn mức đoán): không quá phần nó chưa dùng tới. Nó được vào vì máy có đủ chừng đó. Xin 5 GB, đang dùng 4,5 thì lấy nhanh cỡ nào cũng chỉ còn 0,5 (và một phần mười châm chước).
  Người gọi có khi khai thiếu, nên ít nhất vẫn phải đủ cho phần nó lấy được tới nhịp nhìn kế ở tốc độ vừa bùng (0,12 giây): 13 GB/s thì 1,6 GB, tức trống 20 %; nạp dữ liệu thường 3–6 GB/s thì 0,7 GB trở xuống,
  là dưới cả phanh. Qua đúng mức đã xin rồi (chưa quá một phần mười) thì tính cả cú nó từng bùng;
- **đã vượt phần đó**: bằng cú lớn nhất nó từng bùng, không quá tốc độ của nó × 0,3 giây (hai nhịp nhìn, một nhịp trễ, và tín hiệu), nhưng ít nhất 1,5 GB (một nhịp nhìn và tín hiệu, ở 13 GB/s). Bị cho đứng giữa chừng, vừa được chạy trong 2 giây đã
  bùng tiếp thì vẫn là cú cũ, cộng lại; cách ra thì là cú khác.

**Nhịp nhìn trễ thì hog biết, và đợi thêm một lát.** Trên máy bận, một nhịp có thể tới trễ vài trăm mili giây, và thứ đang bùng có thêm chừng đó thời gian. hog so lúc nhìn với lúc đã định. Có hai chuyện khác hẳn nhau:

- *thỉnh thoảng trễ một nhịp*: trong nửa phút đầu của lượt nghỉ, nhịp trễ nhất của phút vừa rồi (tối đa nửa giây) được cộng vào thời gian ở trên, nên lệnh cần nhiều chỗ hơn mới được chạy tiếp. Còn trong phần **người gọi** đã khai thì không đòi quá phần nó chưa dùng; phần do hog đoán
  thì không phải lời của ai. Hết nửa phút thì thôi tính. Đó là cớ để chạy tiếp muộn hơn, **không bao giờ là cớ để dừng hẳn**;
- *nhịp nào cũng trễ*, tức ba nhịp liền trễ từ 0,1 giây: máy đang nghẹt, và nhịp kế chắc chắn cũng trễ. Hai nhịp liền đều thấy nó phình thì tốc độ đo được là thật (tính dư một nửa). Chỉ một nhịp thấy thì nó có thể vừa bắt đầu ngay trước nhịp đó, và không ai biết nó nhanh cỡ nào: tính
  theo tốc độ nhanh nhất đã từng đo (13 GB/s). Như vậy cho tới khi máy hết nghẹt; nghẹt liền 15 phút thì nó bị dừng như mọi lượt nghỉ quá lâu.

Đo lúc máy bận nhất (25/12, tải 266–299): luồng canh ngủ 50 ms thì tỉnh trễ 2 ms, tệ nhất trong 300 nhịp là 3,9 ms. Riêng CPU kín thì không làm hog nhìn trễ; nhịp trễ là lúc macOS trả lời chậm hoặc máy đang tràn ra ổ. Sổ ghi mỗi lần như vậy (`late`, mục 4). Ngày đầu chạy thật: 69 trong 288 lệnh có một nhịp trễ từ 0,15 giây, ở giữa là 0,96, tệ nhất 2,6 giây.

Nguyên nhân (đo 25/12 bằng một chương trình nhỏ nhìn mỗi 50 ms suốt giờ làm việc): luồng ở mức cao nhất dành cho app (`userInteractive`) vẫn phải đợi khi tải lên trên 130, dậy trễ tới 0,9 giây, và luồng hỏi danh sách tiến trình mất tới 1,4 giây. Phép đo ngày trước không thấy vì tải lúc đó toàn là
lệnh đã hạ `nice`; ngoài đời còn có máy ảo và app ở cùng mức ưu tiên. Nên những luồng canh lệnh chạy theo **lịch thời gian thực** của macOS (`THREAD_TIME_CONSTRAINT_POLICY`, thứ các app âm thanh dùng, không cần quyền gì; `OnTime`): nói trước mỗi 50 ms cần 5 ms, và được xếp trước mọi luồng thường. Đo cạnh nhau hai phút ở tải 270–305:

| | Dậy trễ nhất | Đọc danh sách tiến trình lâu nhất |
| --- | --- | --- |
| mức cao nhất của app | 85 ms | 118 ms |
| thời gian thực | 0 ms | 2 ms |

Chỉ dành cho luồng làm vài mili giây rồi lại chờ: vòng canh, luồng đọc cây tiến trình, phần nền, và việc dừng một lệnh. Luồng nào chạy mãi không nghỉ thì macOS tự đưa về mức thường.

Hai bản nháp đầu để số trễ lọt vào quyết định dừng hẳn: một nhịp trễ 0,35 giây là đủ để một lệnh vừa nạp một khối 1,3 GB bị dừng lúc máy còn trống 45 %. Người soát tính ra, trước khi bản nào kịp cài. Nhịp ngay sau khi cho nghỉ thì không tính là trễ: việc cho nghỉ tự nó tốn thời gian,
và thứ đang đứng thì không lấy gì.

Chỉ tính phần vượt mức cao nhất nó từng dùng: trả lại rồi lấy lại thì không phải là phình, trừ khi hog đã thôi giữ phần đó cho nó và lệnh khác đã vào. Chạy yên được một phút thì chuyện cũ coi như không có.

- Chương trình nạp ba khối 1,3 GB, cách nhau vài giây: mỗi khối nghỉ chừng 3 giây rồi đi tiếp.
- Thứ bùng mãi ở 13 GB/s: sau ba bốn lần thì cần 3,9 GB, là trống 34 %. Không có, mà các lệnh khác trả lại hết cũng không đủ, thì sau 30 giây nghỉ nó bị dừng hẳn (`burst`), lúc máy vẫn còn dư. Các lệnh khác trả lại đủ thì nó đợi, tối đa 3 phút: có lệnh
  đang nghỉ thì không ai được vào, nên nó không được giữ cả hàng lâu hơn thế. "Không đủ" phải đúng liền 10 giây: lệnh kia vừa xong thì phiếu mất ngay, còn mức trống vài giây sau mới lên, và bản trước đã dừng oan đúng ở khoảng đó.

Đã thử ba cách khác. Cho chạy tiếp như lệnh thường: mô phỏng thấy máy xuống 0,2 %. Đòi đủ chỗ theo tốc độ ngay từ lần đầu: chạy lại các lệnh thật của một buổi tối thì một lệnh nạp khối lớn bị dừng đi dừng lại cả trăm lần. Cộng dồn mọi cú từ lúc lệnh bắt đầu: lệnh nạp ba khối,
dùng đúng phần đã xin, bị dừng hẳn khi máy còn trống 24 %, và gọi lại bao nhiêu lần cũng vậy.

**Phần xin do hog đoán** (`--soft`, cửa ở mục 11 dùng) thì không có lời hứa nào để mà vượt. Nó cũng đi theo mức dùng thật, thêm hai điều:

- sau 2 phút mà dùng ít hơn hẳn thì hạ xuống đỉnh × 1,2: một máy chủ mở để thử, một bản dựng chạy xong còn đứng đó, không giữ chỗ của lệnh khác hàng giờ. Phần người gọi khai thì không tự hạ: họ có thể biết bước nặng còn ở phía sau;
- máy không trống tới mức đoán thì vào với phần đang có (từ 1 GB): sau 1 phút nếu việc đang chạy có xong hết cũng không đủ, sau 3 phút nếu đã có được quá nửa. Máy mở nhiều app có thể không bao giờ trống
  tới con số đoán.

**Máy thiếu RAM thì các lệnh nhường nhau theo một hàng duy nhất**, người canh nào cũng tính ra cùng thứ tự: hạng thấp nhất trước, cùng hạng thì lệnh dùng quá dự tính (`over`), rồi lệnh vào sau cùng; lệnh đang giữ gì đó ở ngoài máy (bên
dưới) thì sau tất cả.
**Lệnh dưới 0,5 GB không đứng trong hàng và không bao giờ bị đụng**, bất kể nó làm gì và phình nhanh cỡ nào: đụng cũng không được gì cho máy, mà một chương trình lạ đang làm dở việc trên máy chủ thì hầu như luôn nhỏ như
vậy. Qua 0,5 GB thì nhịp kế tiếp (50 ms) đã xét tới nó. Lệnh vượt phần đã xin thì tính từ 0,25 GB: bảy lệnh cùng xin 0,1 rồi cùng phình tới 0,49 là 3 GB mà không ai đứng trong hàng.

| Máy | Khi nào | hog làm gì |
| --- | --- | --- |
| thiếu | dưới phanh (15 %) liền 3 giây, hoặc macOS báo nguy hiểm | **tạm dừng** (`SIGSTOP`) cả cây của lệnh tới lượt; 3 giây sau chưa đủ thì tới lệnh kế. Đã nghỉ 10 giây **và** máy thiếu liền 10 giây thì **dừng hẳn** một lệnh |
| sắp cạn hẳn | dưới 2/3 mức phanh (10 %), hoặc đang tụt tới đó trong chưa đầy 1 giây | lệnh đang phình nhanh dừng lại ngay, không đợi ai; lệnh tới lượt cũng vậy. Đã nghỉ 2 giây và máy ở dưới mức đó liền 1 giây thì dừng hẳn |

- **Dừng hẳn là mất việc, nên một số đo xấu không bao giờ đủ.** Mức trống của macOS đổi liên tục (đo lúc rảnh: 52 lần trong 40 giây, 20 lần đảo chiều ngay lần đọc sau), nên thời hạn đếm từ lúc máy bắt đầu thiếu liền mạch
  chứ không chỉ từ lúc lệnh bắt đầu nghỉ. Đếm theo lệnh thì ba lệnh nghỉ yên ở 16 % cùng chết vì một cú chạm 14 % dài 0,3 giây.
- Đang tụt nhanh mà chưa tới mức sắp cạn thì chỉ tạm dừng, không dừng hẳn ai vì đà tụt.
- Tạm dừng chỉ chặn đà phình, **không trả lại RAM** (đo: 259 MB vẫn là 259 MB sau 5 giây), nên lúc gấp không được chờ lâu.
- Mỗi lúc chỉ dừng hẳn một lệnh. Phiếu ghi `leaving`, lệnh kế đợi nó đi xong (tối đa 8 giây, lúc sắp cạn 2 giây, vì phần nặng của nó đã bị cắt ngay), rồi đợi thêm 3 giây, lúc sắp cạn 1 giây, để số đo kịp hiện phần vừa được
  trả. Hết 15 phút tạm dừng (bên dưới) cũng từng lệnh một như vậy.
- Tới lượt mà người canh không làm (nó treo) thì sau 3 giây, lúc gấp là 1–4 giây, lệnh kế cũng nhường: một người canh hỏng không được giữ chân những người khác. Chỉ lệnh **kết thúc** mới làm lệnh kế đợi thêm; lệnh khác vừa
  nghỉ thì không, nếu không thì một lệnh nghỉ rồi chạy lại liên tục khiến không ai tới lượt.
- **Mức trống của macOS chậm hơn sự thật.** `kern.memorystatus_level` chỉ trừ phần ghim và phần nén, nên một lệnh vừa bị dừng trả lại 0,8 GB mà con số gần như không nhúc nhích. hog đọc thêm số trang không ai dùng
  (`vm.page_free_count`): có từ 0,6 GB thì chưa phải thiếu, và lệnh đang nghỉ được chạy tiếp khi có đủ nửa phần nó phải lấy lại. Không có số này thì hog dừng oan lệnh kế.
- Đủ chỗ trở lại liền 3 giây thì **chạy tiếp** (`SIGCONT`), từng lệnh một, cũ trước, lệnh kế lại đợi đủ 3 giây: hai lệnh không được cùng tính một khoảng trống. Không mất gì. Đủ là trên phanh 6 điểm, hoặc 2 điểm khi không còn
  lệnh lớn nào đang chạy để mà trả thêm; **nghỉ cộng lại quá 30 giây thì chỉ cần 2 và 0 điểm** (chạy yên được một phút thì đếm lại từ đầu). Mọi lệnh cùng nghỉ ở mức 16 % thì không còn gì tự thay đổi nữa: để vậy thì đúng 15 phút sau chúng bị dừng vô ích (mô phỏng: 4 trên 10 lần
  dừng là vì thế). Chạy tiếp thì hoặc nó xong, hoặc máy lại thiếu và có một lệnh nhường hẳn. Tạm dừng quá 15 phút thì dừng hẳn, để phiên gọi nó không treo mãi. Lệnh đang nghỉ mà phần lớn của nó đã bị ai đó tắt (còn dưới
  0,25 GB) thì chạy tiếp ngay.
- **Lệnh đang nghỉ xét theo mức trung bình 3 giây**, không theo từng số đo. hog cho nghỉ đúng lúc mức trống chạm phanh, nên nó nằm lại ngay đó và nhấp nháy giữa 14 và 15: xét từng số thì không bao giờ thiếu đủ lâu, cũng không bao
  giờ đủ chỗ đủ lâu. Riêng mức sắp cạn vẫn xét theo từng số đo.
- **Máy vừa ngủ dậy hay vừa nghẹt lâu** thì phiếu nào cũng cũ như nhau, ai cũng tưởng những người khác đã bỏ đi. Nên sau một khoảng hở dài, mọi người canh đợi thêm vài giây cho phiếu được ghi lại rồi mới xét tới lượt ai. Đợi rồi thì
  phải nhìn đều được 3 giây mới được đợi lần nữa: trên một máy nghẹt tới mức cứ 20 giây mới kịp nhìn một, hai lần, lần nào cũng đợi thì không bao giờ có ai dừng. Hở quá 2 phút thì chắc chắn là máy ngủ, nên luôn được đợi.
- Giờ có người ngồi máy thì phanh là 20 %, nhưng lệnh đang chạy từ trước **giữ mức phanh lúc nó vào**: việc chạy qua đêm không bị dừng chỉ vì đồng hồ điểm 8 giờ.
- Trong lúc tạm dừng, nhịp nào cũng soát lại: thứ gì trong cây còn chạy (vừa sinh ra, lỡ mất tín hiệu vì đang đổi sang chương trình khác, hay bị ai cho chạy tiếp) thì dừng lại lần nữa; thứ đã bị cho đứng mà không còn thuộc
  lệnh (một app nó mở, cha vừa mất) thì được thả ngay. Dừng thì cha trước con sau, chạy
  tiếp thì con trước cha sau: `zsh` thấy con trong `( )` đứng lại sẽ tự đánh thức nó, còn shell có điều khiển việc thấy con đứng thì coi là bị treo và đi tiếp dòng sau.

**Đứng yên** 10 phút không dùng CPU: có thể nó treo, cũng có thể nó đang đợi máy ảo, điện thoại, một bản dựng ở máy khác hay một câu trả lời, và nhìn từ đây thì giống hệt nhau. Nên hog **không dừng nó**, chỉ thôi giữ chỗ (`quiet`): từ đó phần của nó là
mức đang dùng × 1,2 và không chiếm phần của hàng, tới khi nó làm việc lại. Xin chạy một mình thì thôi hẳn, vì lệnh khác có thể đã vào. Lệnh gọi được báo một câu (treo thật thì `hog queue cancel`). Trước đây lệnh như vậy bị dừng; lần duy nhất luật đó chạy trong buổi tối ấy là dừng một phiên máy ảo còn đang dùng, người gọi phải mở lại ngay.
CPU tính cả phần của những con đã xong, nên một lệnh gồm nhiều bước ngắn không bị tưởng là đứng yên.

**Cả lệnh, hoặc không gì cả.** Tạm dừng, chạy tiếp, dừng hẳn đều áp cho cả cây. Đã thử tách một lệnh ra (cho phần nặng nghỉ, chừa phần đang ghi ra ngoài) và lần nào cũng vỡ ở chỗ khác, vì phần được chừa sống nhờ
phần kia: dừng `tee` ở đầu ra thì `psql` chết theo, dừng một bước nặng thì shell đi tiếp dòng sau và đổ dữ liệu dở vào bảng.

**Lệnh đang giữ gì đó ở ngoài máy.** Một `psql` bị cho nghỉ giữa giao dịch thì bảng trên máy chủ vẫn khoá, và mọi người dùng bảng đó đứng theo. hog nhận những chương trình như vậy bằng dữ liệu `Resources/outside/*.json`
(khách cơ sở dữ liệu, công cụ di trú, công cụ hạ tầng, lệnh chạy qua `ssh`…), thêm hoặc sửa ở `~/.config/hog/outside.d/`; chương trình ở trong cây của lệnh, hoặc đang đọc thứ lệnh ghi ra qua ống (`hog run xuất | psql`).
Tìm theo ống chứ không theo nhóm tiến trình: một script có chung một nhóm cho mọi thứ nó chạy song song, còn `timeout` thì cho con nó một nhóm riêng. Phiếu của lệnh ghi `firm`, và từ 0,5 GB trở lên:

- nó **nhường sau cùng**, kể cả sau những lệnh đang nghỉ;
- nó **không bị cho nghỉ lâu**: chỉ khi máy sắp cạn hẳn liền 1 giây mà không còn ai khác để nhường (hoặc chính nó đang phình nhanh), từ 1 tới 3 giây (tối đa 6 khi RAM đang được trả lại), rồi chạy tiếp hoặc dừng hẳn;
- phình như điên thì cũng phải đứng. Để chạy tiếp thì phải đủ chỗ cho phần nó lấy tới lúc hog nhìn đúng giờ, như với mọi lệnh khác, và thêm một điều:
  - còn trong phần đã khai thì chắc chắn nó sẽ lấy tiếp. Nhịp kế có tới trễ (0,3 giây tính cả nhịp nhìn và tín hiệu, tức trễ chừng 0,18 giây) thì máy vẫn phải còn ít nhất một nửa mức sắp cạn, tính theo tốc độ nhanh nhất trong phút vừa rồi. Lần này chậm hơn lần đó thì đủ chỗ cho cả cú lớn nhất cũng được;
  - đã quá phần khai thì phải đủ chỗ cho cả cú lớn nhất đã thấy trong phút đó, ít nhất 1,5 GB: không ai hứa là nó sẽ thôi.

  Bùng nữa thì lại đứng, và trong một phút hog nhìn nó mỗi 50 ms.
  Sau 3 giây vẫn không đủ thì bị dừng hẳn: máy sập thì chẳng giữ được giao dịch nào. Mức trống còn đang tăng, tức là có thứ đang trả RAM lại, hay lệnh khác phải nhường trước nó, thì đợi thêm tối đa 3 giây; rơi đều qua cả ba giây (hơn 1,25 điểm mỗi giây) thì không đợi ai. Mức trống vừa tụt trong giây cuối thì chưa cho chạy tiếp;
- chờ máy chủ mà không dùng CPU thì không phải là đứng yên.

Thứ không giữ khoá của ai (`git push`, `npm publish`, đẩy bản web…) **không** nằm trong danh sách: đứt giữa chừng thì phần đã gửi vẫn đúng, chạy lại là xong, còn chúng hay kéo theo cả bộ test hay bản dựng ngay bên dưới. Nhận
theo **tên**, và hỏi lại mỗi giây với chương trình thông dịch (`poetry run alembic` là một Python biến thành Python khác, cùng tiến trình, cùng tên): một script tự viết nối thẳng tới cơ sở dữ liệu ở máy khác thì hog không biết. Không nhận theo kết nối đang mở, vì dev server nào cũng giữ sẵn vài kết nối.

**Dừng hẳn thì theo đúng thứ tự này**, lệnh nào cũng vậy, để không có gì mới bắt đầu và ít để lại việc dở ở nơi khác nhất:

1. ghi vào phiếu những tiến trình sắp bị giữ, để hog chết giữa chừng thì người đọc hàng kế tiếp thả chúng ra;
2. cho cả cây đứng yên: không shell nào sang dòng sau, không ống nào đóng, không gì phình thêm;
3. báo dừng (`SIGTERM`) cho các chương trình đang giữ thứ ở ngoài **trong lúc chúng và bên đổ dữ liệu còn đứng**, rồi cho chúng tỉnh lại cùng những gì chúng đã mở (có công cụ phải hỏi con của nó rồi mới nhả khoá). Đợi tối đa 1,5 giây
   khi gấp, 5 giây khi không, còn thì cắt. Máy chủ thấy kết nối đứt thì bỏ phần làm dở; nếu bên đổ dữ liệu chết trước, nó tưởng dữ liệu đã hết và giữ lại nửa phần đầu;
4. báo dừng cho mọi tiến trình còn lại **rồi mới** cho chúng tỉnh lại. Thứ không phải shell nhận `SIGTERM`, shell thì theo bảng dưới; máy sắp cạn thì tiến trình lớn nhất bị cắt ngay;
5. còn gì sau 2,5 giây (shell đang tự dọn thì 5 giây) thì cắt. Trong lúc đó mà có chương trình mới bắt đầu ghi ra ngoài, hoặc phình quá 0,3 GB, thì cắt cả cây ngay: một shell đã đi tiếp dòng sau.

**Báo cho shell bằng tín hiệu nào.** Nhiều script trả lại mã nguồn đã sửa tạm bằng `trap … EXIT`: cắt ngang là để lại mã hỏng. Còn script viết `trap … EXIT INT TERM` hay `trap … EXIT HUP INT TERM` mà quên `exit` thì nhận đúng tín
hiệu đó sẽ dọn xong rồi **chạy tiếp dòng sau**, với dữ liệu dở. Đo trên mọi shell của macOS, lúc shell đang đứng yên:

| Shell | Tín hiệu | Vì sao |
| --- | --- | --- |
| `bash` (`sh` là nó), `ksh` | `SIGXCPU` | chạy `trap … EXIT` rồi kết thúc, và hầu như không script nào đặt trap cho nó. `nohup` cũng không che được |
| `bash` có trap cho `TERM` hay `HUP` mà không có trap `EXIT` | `SIGTERM` / `SIGHUP` | phần tự dọn chỉ nằm ở trap đó. Nhân nói được là loại nào: có `trap … EXIT` thì shell mới tự bắt `SIGXCPU` |
| `zsh` | `SIGHUP` | với `SIGXCPU` nó không chạy `trap … EXIT`. Shell của phiên thì cửa đã đặt sẵn trap cho `SIGXCPU` (mục 11), hog hỏi nhân thấy vậy thì dùng nó |
| `dash` và shell khác | `SIGHUP` | `dash` nhận `SIGXCPU` lúc đang đứng yên thì kẹt; nó vốn không chạy `trap … EXIT` khi bị tín hiệu dừng |
| `zsh`, `dash` bỏ qua `SIGHUP` (`nohup`) | `SIGTERM` | |

Còn sót: script `zsh` / `dash` có trap cho `HUP` mà quên `exit`, và script `bash` có trap cho `TERM` mà vừa không có trap `EXIT` vừa quên `exit`, thì vẫn đi tiếp dòng sau (không có hog thì chúng cũng vậy), cho tới khi luật ở bước 5 cắt nó.
Trap cho `TERM` gõ thẳng trong dòng lệnh của phiên mà không có `EXIT` thì không chạy: shell của phiên chỉ nhận `SIGXCPU`. `ksh` không có trap `EXIT` thì
không dọn, và có khi làm nốt một bước trong `( )`.

Điều hog **không** hứa được, đã thử với PostgreSQL thật: câu lệnh máy chủ đang chạy dở vẫn có thể chạy tới hết và được ghi, vì mặc định máy chủ không biết khách đã đi; dữ liệu đổ qua `ssh máy psql` thì đầu bên kia vẫn thấy "hết dữ
liệu" khi `ssh` đứt. Nên câu hog nói lúc dừng một lệnh như vậy có thêm: kiểm lại bên đó trước khi chạy lại. Không dùng ngắt (`SIGINT`) để huỷ câu đang chạy: `psql` bị ngắt thì đi tiếp câu sau, có khi ghi cả phần dở.
Hai chỗ nhìn ống còn sai, đều hiếm: ống có tên (`mkfifo`) thì hog không thấy, khách đọc nó sẽ thấy "hết dữ liệu"; và một ống mà lệnh chỉ thừa hưởng chứ không ghi vào (`exec 3> >(psql)` rồi `hog run`) thì hog tưởng là có, dừng lệnh là ngắt cả
khách đó.

**Thời gian không ai nhìn thì không tính.** Hai nhịp canh cách nhau quá 5 giây (máy ngủ, hog bị dừng, đồng hồ chỉnh lại) thì mọi mốc dời theo phần dư: gập máy nửa giờ không biến một lệnh đang chạy thành lệnh
đứng yên nửa giờ. Phút chờ trong hàng cũng vậy.

**Không bao giờ chờ ai.** Vòng canh đọc mức RAM trống của máy trên luồng của nó; cây tiến trình thì hỏi ở một luồng riêng, quá nửa giây chưa trả lời thì dùng danh sách trước. Lý do: đo được macOS giữ lời gọi liệt
kê mọi tiến trình (`KERN_PROC`, thứ `ps` dùng) từ 6 giây tới cả phút trong lúc một app đang được mở trong máy ảo iOS. Các lời gọi hog dùng (`proc_listallpids`, `proc_pidinfo`, `proc_pid_rusage`) không bị giữ theo,
nhưng người canh thì không được sống nhờ điều đó. Ghi phiếu và ghi nhật ký cũng ở luồng riêng: lúc máy tràn ra ổ, ghi một file nhỏ có thể mất vài giây. Lúc phải dừng một lệnh thì cho nó đứng yên trước, rồi mới nói và ghi sổ.

## 7. Trần của nhân (`--cap`)

`RLIMIT_AS` đặt thẳng một số nhỏ thì macOS từ chối, vì tiến trình nào cũng có sẵn khoảng 466 GB bản đồ địa chỉ. Đặt bằng *phần đang có + X* thì nhân chặn thật, con cháu thừa hưởng, và chặn được cả bộ đệm
ảnh (`IOSurface`) — thứ đã làm sập máy ở mục 1. hog tự gọi lại chính nó (`hog __exec`) để đặt trần rồi biến thành lệnh thật.

Trần tính theo địa chỉ, không theo RAM dùng thật, nên công cụ giữ chỗ trước (V8, WebAssembly) cần dư nhiều: đo thấy `node`, `git`, `python3` chạy được từ 1 GB, `node` có WebAssembly 16 GB, `deno` 64 GB. Vì
vậy đây là lựa chọn của từng lệnh, không bật chung.

## 8. hog hỏng thì sao

- Mỗi lệnh có người canh riêng: một người canh chết không kéo theo lệnh khác, và phiếu của nó hết giá trị ngay.
- Vòng chờ và vòng canh không ép kiểu, không chia hay đổi số có thể bẫy; đọc ghi hỏng thì bỏ qua nhịp đó.
- Thư mục hàng không dùng được (bị thay bằng liên kết, của người khác): vẫn chạy, vẫn canh RAM, chỉ không xếp hàng. Phần nền cũng vậy với những lệnh nó đang canh.
- `hog run` nhận `SIGINT` / `SIGTERM` / `SIGHUP`: tín hiệu thường tới **cả nhóm** (Ctrl-C trong terminal, công cụ gọi nó hết giờ), nghĩa là lệnh cũng đã nghe và đang tự dọn. Dừng nó đúng lúc đó là để lại việc dở, nên hog cho nó
  tối đa 3 giây, vẫn canh như thường (đang tạm dừng thì thả ra để nó dọn được), rồi mới dừng những gì còn lại. Tín hiệu thứ hai, cách ít nhất nửa giây, thì dừng ngay. Không để lệnh nào chạy tiếp mà không ai canh.
- **Ai gửi tín hiệu dừng thì ghi lại** (`SignalSender`), vào nhật ký và vào lời báo dừng: tên và số tiến trình gửi, phiên Claude đã gọi nó, và đúng câu lệnh đó. Một `pkill` có mẫu rộng quá kéo theo lệnh của phiên khác rồi biến mất ngay, người lần lại chỉ thấy mã 143. Nên tên và cha của nó được hỏi nhân ngay trong lúc nhận tín hiệu, còn câu lệnh thì đọc từ shell đã gọi nó, thường còn sống vì đang chạy tiếp dòng sau. Dòng lệnh của shell trong một phiên có cả nghìn chữ đứng trước phần cần đọc, nên chỉ lấy câu có chữ đó, tách từ như shell để bí mật có dấu cách cũng bị che trọn. Lệnh bị báo dừng lúc còn đang chờ, và người canh bị báo đi, thì có dòng `told` riêng. Phím bấm trong terminal thì người gửi là chương trình giữ terminal đó.
- `hog run` nằm trong một lượt đã có thì không còn việc gì để làm: nó **biến thành** chính lệnh đó (cùng số tiến trình), nên tín hiệu và mã thoát là của lệnh.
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
- **Thứ lệnh của phiên bỏ lại** (`nohup … &`, `(… &)`), từ 1 GB, mà không phiếu nào ghi là của mình (`orphans`: một daemon của bản dựng đang được canh thì không canh lần nữa, hai người canh là dừng nửa lệnh): cha đã mất nên chỉ còn biến môi trường `CLAUDECODE=1` mà Claude Code đặt cho mọi lệnh là nói được nó từ đâu ra. macOS giấu môi trường của chương trình
  hệ thống (shell chẳng hạn) nên hỏi cả những gì chạy bên dưới. Không bao giờ nhận, kể cả khi do một lệnh mở: những thứ thuộc về người khác (mục 6), và thứ gắn với một cửa sổ terminal. Lượt tìm này đi qua mọi tiến trình, tốn khoảng 1 ms, hai giây một lần.
  Câu "không phải của phiên nào" được nhớ một phút, riêng tiến trình bật chưa quá 5 giây thì một giây sau hỏi lại: lúc đó nó có thể còn là `sh` hay `env` của macOS sắp đổi thành chương trình thật, mà macOS thì giấu môi trường của các chương trình ấy.

App do người mở (trình duyệt, editor…) không bao giờ bị đụng.

**Giữ máy thức khi còn lệnh** (`StayAwake`). macOS nhìn người chứ không nhìn việc: không ai ngồi máy, màn hình tắt, thì một phút sau máy ngủ (`pmset sleep`), đang chạy gì cũng vậy. Đã gặp: chương trình cuối cùng giữ máy thức vừa thoát thì năm giây sau máy ngủ giữa ba lệnh, các phiên mất 75 phút. Nên phần nền
giữ đúng thứ mà `caffeinate -i` giữ (`PreventUserIdleSystemSleep`, xem bằng `pmset -g assertions`):

- **Khi nào:** có lệnh của hàng đang chạy hoặc đang đứng trong hàng, và thêm 15 phút sau lệnh cuối, vì phiên còn đọc và nghĩ giữa hai lệnh (một ngày làm việc, khoảng trống dài nhất chưa tới 9 phút). Lệnh để lúc không ai ngồi máy thì chỉ tính trong giờ đó, không thì nó giữ máy thức cả ngày.
- **Không khi nào:** đang chạy pin, hay macOS không nói được là có cắm điện; sáu giờ liền không lệnh nào xong (thứ đang chạy bị treo, hoặc không bao giờ xong); thứ phần nền chỉ nhặt được, vì đó có thể là một máy chủ ở lại nhiều ngày (lệnh mất người canh cũng thành như vậy, hiếm nên chấp nhận); và khi `queue.keepAwake` là `false`.
- **Không đổi gì khác:** màn hình vẫn tắt; gập nắp, chọn Sleep hay pin cạn thì máy vẫn ngủ, và máy tự thức vài giây lúc gập nắp thì cũng ngủ lại như thường. Phần nền chết kiểu gì thì macOS cũng thu lại ngay.
- Hỏi macOS là việc của luồng khác, năm giây một lần cùng lúc ghi nhịp. Thời gian đo bằng đồng hồ không chạy khi máy ngủ.

Nó canh nhiều lệnh trên một luồng, nên việc dừng hẳn (có khi vài giây, vì script được tự dọn) chạy ở luồng riêng: trong lúc đó các lệnh kia vẫn được nhìn. Bị yêu cầu thoát thì nó dừng cho xong lệnh đang dừng dở: tối đa 9 giây, quá nữa thì cắt nốt phần còn lại, vì `launchd` không đợi, mà lệnh bị bỏ dở thì được đánh thức sau đó sẽ chạy tiếp từ giữa.

Phần nền chạy dưới launchd nên **không đọc được** `~/Desktop`, `~/Documents` (macOS chặn): sổ của nó nằm ở `~/.local/state/hog/`, và nó chỉ hỏi nhân về tiến trình, không mở file trong thư mục dự án.

**Chạy thử không được đụng máy thật.** Số đo giả (`HOG_QUEUE_TEST`) chỉ có tác dụng khi đi cùng một thư mục hàng riêng (`HOG_QUEUE_DIR`), và phần nền khi đó không nhìn phiên Claude nào của máy: đã có lần một bản chạy thử tưởng máy cạn RAM và cho một
lệnh thật nghỉ gần một phút.

`hog keeper status` cho biết nó có đang sống không (nhịp ghi mỗi 5 giây ở `keeper.json`). Ghi nhịp và đọc lại cấu hình là việc của luồng khác: ổ nghẹt vì máy đang tràn RAM thì một file có khi mất vài giây, mà luồng canh thì không được đứng đợi.

**Cập nhật hog** (`scripts/install.sh`): bản mới phải tự chạy được một lệnh thật rồi mới thay, thay nguyên khối; phần nền không lên với bản mới thì trả bản cũ về. Lệnh đang chờ và đang chạy không bị đụng: người
canh của chúng là tiến trình riêng.

## 10. Lệnh và mã thoát

```text
hog run [--ram GB] [--name chữ] [--where chữ] [--project chữ] [--urgent | --yield] [--alone] [--calm] [--when-away] [--asked chữ | --no-build chữ] [--wait phút] [--cap GB] -- <lệnh…>
hog queue [--json]          hog queue cancel|first|resume <số>          hog queue off [--minutes 60] | on
hog enter --for $$ [--soft] [--quick] [--kind chữ] [các cờ của hog run]          hog gate          (mục 11)
hog keeper status
```

Dòng đầu của `hog queue` nói cả RAM trống lẫn CPU còn rảnh, và khi CPU là thứ giữ hàng lại thì nói cần tới mức nào. Chỉ có RAM thì người đọc kết luận sai: đã có lần máy trống 9,8 GB, mười lăm lệnh đứng chờ, trông như hàng bị kẹt, trong khi CPU rảnh 0 %.

Một đối số có dấu cách là cả câu lệnh shell. Lời của hog chỉ ra stderr, stdout là của lệnh. Mã thoát là của lệnh, hoặc `75` chưa tới lượt (chưa chạy gì) · `127` không chạy được · `130` bị huỷ · `137` bị dừng ·
`2` dùng sai / xin quá sức máy. Lệnh con thấy `HOG_RUN=<số>`; `HOG_RUN_ALIAS` đặt thêm một tên biến cho công cụ khác cùng hàng.

## 11. Cửa cho phiên Claude (`hog gate`, `hog enter`)

Claude Code gọi một hook trước mỗi lệnh. `hog gate` là hook đó: đọc JSON ở stdin, trả JSON hoặc im lặng.

| Lệnh của phiên | hog trả lời |
| --- | --- |
| nhẹ, hoặc đã ở trong hàng (`hog run`, `hog enter`, `<công cụ> heavy …`) | im lặng: chạy đúng như đã gõ |
| nặng, máy còn chỗ | thêm một dòng xin lượt ở trước, lệnh gốc nguyên văn ở dòng sau. Lỡ có lệnh khác nhanh chân hơn thì nó chờ nhiều nhất nửa thời hạn của lệnh rồi trả mã 75 kèm lý do; chờ tới hết hạn thì phiên chỉ thấy "quá giờ" |
| nặng, máy hết chỗ, phiên chính | như trên và cho chạy nền. Phiên được báo: đứng thứ mấy, vì sao chờ, xong sẽ có thông báo |
| nặng, máy hết chỗ, agent phụ hoặc phiên một lượt (`claude -p`) | như trên nhưng chờ tại chỗ, tối đa 10 phút: chúng trả lời xong là hết, việc để ở nền mất theo |
| bật thứ ở lại lâu (máy ảo, container) mà thiếu RAM | từ chối, kèm cần bao nhiêu và đang trống bao nhiêu |
| dựng app, bật máy ảo, phiên tự làm việc, lúc có người ngồi máy (mục 5) | chạy nền và nói giờ nó tự chạy; thứ không xếp hàng được (`simctl boot` trần) thì từ chối, kèm cách để dành và cách nói là người ngồi máy đã bảo. Agent phụ cũng bị từ chối và được bảo báo phiên chính: chờ tại chỗ thì hết giờ, để ở nền thì người đợi nó phải đợi tới tối |
| `--when-away` | của ai cũng chạy nền, kèm giờ nó tự chạy |
| dừng tiến trình quá rộng, tắt máy, đóng app của người dùng, dừng chính hog | từ chối, kèm cách làm đúng |
| nặng, trong Monitor | từ chối, kèm cách gọi `hog run`: Claude Code không cho hook sửa lệnh của Monitor |

Hook không nói "cho phép" hay "không": quyền chạy vẫn do luật của phiên. Phiên Claude cũng không tắt được hàng (`hog queue off`), công tắc đó của người ngồi máy.

**Vào cửa bằng chính shell của phiên.** Dòng thêm vào:

```text
hog enter --for $$ --soft --ram 3 --wait 240 --kind jest --where web-app --quick --name '…'; case $? in 75|130|137|143) exit;; esac; trap 'exit 137' XCPU
<lệnh gốc, nguyên văn>
```

Không bọc trong `bash -c`, nên `cd`, biến, hàm, heredoc, dấu trích dẫn giữ đúng nghĩa, `cd` còn hiệu lực ở lệnh sau, mã thoát là của lệnh gốc. `hog enter` mở một tiến trình canh tách khỏi shell (phiên riêng
của nhân, chỉ giữ stderr), tiến trình đó giữ phiếu từ lúc chờ tới lúc xong; tới lượt thì shell được hạ mức ưu tiên và đi tiếp, từ đó áp đúng mục 6 cho cả cây của shell. `--for` phải là một tiến trình cha của lệnh gọi, và là shell đang chạy một script hay một dòng lệnh: gõ nhầm số (`$PPID` thay cho `$$` là chính phiên Claude) thì từ chối chứ không canh nhầm ai.

- `trap 'exit 137' XCPU` là lối hog dùng khi phải dừng shell của phiên: nó tự dọn (`trap … EXIT` của lệnh gốc vẫn chạy), báo mã 137, và không sang dòng sau dù lệnh gốc tự đặt trap cho `HUP`, `INT`, `TERM`. Không lệnh nào thấy khác
  đi: gần như không ai dùng tín hiệu này, và subshell không thừa hưởng trap.
- Shell xong thì người canh **nhả stderr ngay**, người đọc kết quả không phải đợi hog.
- Shell xong mà để lại việc nặng (`nohup … &`, từ 0,3 GB) thì hog **canh tiếp** tới khi việc đó xong: đây là một trong những thứ đã làm sập máy. Thứ nhỏ hơn thì thả sau vài giây; thứ đứng yên 10 phút
  (một máy chủ chẳng hạn) thì chỉ thả chỗ, không dừng. Shell thoát ngay trong một mili giây cũng vậy: người canh ghi nhớ nhóm tiến trình của nó trước khi cho nó đi tiếp.
- Phiên bỏ cuộc lúc còn đang chờ thì phiếu tự rút.
- Lúc phải dừng (137) hog nói lý do trước rồi mới dừng: shell mất thì không còn ai đọc.

**Đọc câu lệnh.** Một bộ đọc duy nhất (`ShellReader`) cho cả hai câu hỏi *nặng không* và *dừng quá rộng không*: nháy, `\`, chú thích, heredoc với mọi kiểu dấu kết thúc, `$(…)` / backtick / `<(…)` ở đúng
chỗ shell chạy chúng (trong nháy đơn là chữ, trong nháy kép và heredoc không nháy là lệnh), `&` dính liền chữ, nhóm, hàm, `case`. Đọc một lượt, chi phí theo độ dài: câu 300 KB mất 2–20 ms. `ShellWalk` đi theo câu
lệnh như shell đi: `cd`, biến, mảng, đối số, vòng `for` (thử từng giá trị), hàm, `eval`, `bash -c`, `find -exec`, `xargs`, lệnh bọc ngoài (`nice`, `timeout`, `sudo -u`, `poetry run`…), script được gọi (có đuôi `.sh`, hoặc
dòng đầu là `#!…sh`), script do chính câu lệnh đó sắp ghi ra, và `scripts` trong `package.json` gần nhất (`npm run ci`, `yarn ci`, `node --run ci`). Shell con (`bash -c`, `( … )`, `$(…)`, `hog run -- …`, heredoc đưa cho shell) thấy hàm của shell ngoài, còn hàm khai trong đó thì ở lại trong đó. Hàm khai trong `( … )`, `$(…)` mà không ai gọi vẫn được đoán là có thể chạy, nhưng đoán ở cuối câu như mọi hàm khác: lượt xin sau dấu `)` tính cho nó. Mỗi nhánh của `case` bắt đầu từ trạng thái trước `case` (biến, thư mục, hàm, lượt đã xin); sau `esac` thì tính cả những gì mọi nhánh để lại, như sau `if` / `else` (nhánh nào cũng `A+=(…)` thì có đủ phần nối của mọi nhánh). Nhánh kết bằng `;&`, `;;&`, `;|` đọc liền với nhánh sau. `case` lồng quá 20 tầng thì chỉ đếm, không giữ bản chép. Không chạy gì, chỉ đọc file nhỏ, và có chặn trên (số lệnh, số byte, số tầng).

**Nhận ra lệnh nặng.** Nghiêng về bắt nhầm: nhầm thì tốn một lượt chờ, sót thì có thể mất máy. Chữ chỉ *nhắc tên* lệnh (`git commit -m 'sửa `yarn test`'`) thì không tính: commit mà phải chờ lượt thì lúc chạy có thể gom nhầm thứ khác.
`NODE_OPTIONS=--max-old-space-size=8192` tính như `node` tự xin heap lớn. Lệnh chạy trong container đang có sẵn (`docker exec app yarn build`) thì vào hàng chứ không bị từ chối; RAM của nó nằm trong máy ảo nên hog không học gì từ nó.
Tên công cụ, từ khoá trong `package.json`, thư viện nặng và RAM mặc định của từng họ là dữ liệu: `Resources/queue/*.json`, thêm hoặc sửa ở
`~/.config/hog/queue.d/`. Tìm trên cả ổ (`find /`, `grep -r … ~`) cũng vào hàng: gần như không tốn RAM nhưng ăn vài nhân CPU cả phút, người khác cần thấy nó. Đo trên 20.347 lệnh thật của một ngày: 657 lệnh nặng; giữa 0,07 ms, 99 % dưới 16 ms, lâu nhất 0,07 giây.
Cả vòng hỏi cửa (mở `hog gate`, đọc, trả lời) khoảng 15 ms, với một heredoc 300 KB là 30 ms. Cố ý không theo: `make` không nêu đích, lệnh gửi đi máy khác (`ssh`) hay vào `tmux`, và lệnh nằm trong chuỗi của Python hay Node; phần nền vẫn thấy cây tiến trình khi nó lên 1 GB. Người canh của một shell: 4 MB RAM, 0,12 giây CPU trong 6 giây đầu.

**Xin bao nhiêu.** Đỉnh lớn nhất trong 5 lượt gần nhất **cùng loại**, cùng chỗ (không có thì cùng dự án) trong nhật ký, nhân 1,2, không kể lượt bị huỷ và lượt lấy quá cả RAM của máy (lỗi của riêng lượt đó). Chưa có thì theo họ. Loại = họ công cụ + chạy trên bao nhiêu: `jest:files` (nêu đích danh vài file),
`jest:part` (một thư mục, một mẫu), `jest:all` (cả bộ). Năm lượt chạy một file (0,35 GB) không nói gì về cả bộ (3 GB): học lẫn nhau thì nhiều bộ test lớn vào cùng lúc. Lượt hẹp hơn, và dòng nhật ký cũ chưa ghi loại, chỉ được nâng phần xin
lên trên mặc định của họ, không bao giờ hạ xuống. `hog run` cũng ghi họ, nên cửa học được từ cả hai lối vào. Lượt xong trong 5 giây mà dùng chưa tới nửa GB nói được ít, vì có thể nó vừa chạy đã hỏng; nhưng dự án đó chưa cho biết gì hơn mà đã có ba lượt như vậy không báo lỗi, thì chúng vốn thế: xin 1 GB.
Trước đây các lượt đó bị bỏ qua hẳn, nên `deno` cứ bị đoán 5 GB trong khi lượt nào cũng dưới 0,35 GB và xong trước khi hog kịp học.

**`deno test` nêu đích danh từng file** thì hog đọc các file đó như đọc script của `deno run`: không nạp thư viện nặng thì là lệnh nhẹ. Có thư mục, mẫu, hay một chữ có thể là một trong hai thì không chắc, nên vẫn vào hàng.

**Người gọi nói "nhẹ thôi":** `HOG_LIGHT="lý do" <lệnh>`. Tin khi máy còn dư, ghi vào nhật ký; máy chật thì vẫn xếp hàng. (`<TÊN>_LIGHT` của công cụ khác cùng hàng cũng nhận.)

**Dừng quá rộng.** Trên macOS mọi thứ sau mẫu của `pkill` đều là một mẫu nữa: `pkill -f '<mẫu>' -u $(id -u)` khớp cả `--user-data-dir`, đã từng đóng trình soạn thảo cùng mọi phiên trong đó. Từ chối:

- mẫu chung (`node`, `code`, `zsh`…), kể cả viết `node|jest`, `[n]ode`, `/node`, và mẫu gần như khớp mọi thứ (`/`, `.*`). Ngoài vài tên đó thì không kê từ cấm: hog **thử mẫu** trên dòng lệnh mẫu của những thứ người khác đang chạy (`Everybody`: trình soạn thảo và tiến trình phụ, phiên Claude và shell của nó,
  app đang mở, máy ảo, công cụ mà phiên nào cũng có thể đang dùng như `jest`, `metro`, `tsserver`). Khớp là từ chối, nên `n.de`, `Code Helper`, `shell-snapshots`, `node_modules` không cần luật riêng; mẫu nêu đúng thư mục việc của mình thì không khớp gì trong đó. Mẫu thử 0,2 giây chưa xong (`([a-z]+)*$`), hay mọi mẫu của cả dòng thử 0,4 giây chưa xong, hay dài quá 2.000 ký tự, hay làm chính bộ thử mẫu bỏ cuộc vì tốn quá nhiều bộ nhớ, cũng tính là khớp: phiên đang chờ câu trả lời. Đó là giờ CPU của chính việc thử, nên máy bận không làm mẫu nào thành "khớp", và mẫu bình thường (chưa tới 1 mili giây) thì vẫn được thử dù mẫu trước đó đã dùng hết giờ, tới khi cả dòng tốn 1 giây. Con của một tiến trình (`pkill -P $$`) hay danh sách trong file thì
  không cần xét, trừ `-P 1` và con của thứ không phải của phiên này;
- mẫu được đọc **đúng như công cụ đó đọc**. Dấu `|` chỉ tách mẫu khi đứng ngoài ngoặc: `worktrees/(a|b)/` là một mẫu, còn `(a|b)` và `^(a|b)$` là hai (`KillRules.sides`). Cắt ở mọi dấu `|` thì nửa `(a` là biểu thức hỏng, tìm như chữ thường, không trúng gì, và câu đó từng lọt. Phần là biến chưa biết giá trị thì không trúng gì, phần đứng
  cạnh nó vẫn tính. Sau `--` thứ gì cũng là mẫu. `killall -m` khớp một phần tên. `grep` thường và `sed` viết `\|`, `grep -E` và `awk` viết `|`; `-i`, `-F`, `-e` và nhiều cờ dính nhau (`-iE`) đều được hiểu; `grep -f` thì hog không biết giữ lại gì, nên coi như giữ hết.
  Trong `[…]` thì `[` chỉ là chính nó (`[^[]`), `[[.-.]]` là dấu gạch, `[[:<:]]` và `\<` là đầu từ (`Everybody.translated`): bộ biểu thức của Foundation hiểu khác macOS ở ba chỗ này. Mẫu lọc `ps` thì thử cả với số tiến trình, hay tên người dùng cùng chín cột, đứng trước dòng lệnh. Chương trình khác đứng giữa `ps` và `kill` (`python3 -c '… if "x" in line …'`)
  thì từng chuỗi trong mã của nó được thử như một mẫu. `~/…`, `$USER`, `$(git rev-parse --show-toplevel)`, `${x##*/}`, `${x/a/b}`, `printf` được tính ra trước khi thử;
- `awk` giữa `ps` và `kill` được đọc **theo từng luật** (`KillRules.rules`): điều kiện trước `{`, việc làm trong ngoặc. Chỉ luật nào in ra (`print`, `system`, hay không có ngoặc) mới tính; khi chỉ `END` in thì tính các luật đã nhặt thứ để in. Ngoài `/mẫu/` còn có `$11 == "node"` (mọi dòng có một cột đúng bằng chữ đó) và `index($0, "x")`.
  Điều kiện nối bằng `&&` thì chỉ cần một vế chừa lại đúng thứ của mình, nhưng vế có `!(…)` hay có biến chưa biết giá trị thì không tính, và mẫu nằm trong phần việc làm cũng không. `sub(/^ /, "")`, `split(…, / /)` chỉ sửa dòng, không giữ lại dòng nào nên không phải lọc.
  `$8 == "S"` (mọi thứ đang ngủ), `$1 == 501` (mọi thứ của người dùng này), `$2 == 1` (mọi app và thứ mất cha), `$3 == 0` là tất cả; `$2 == 123`, `$1 == pid` là đúng một thứ. Giá trị đưa vào bằng `-v` thì được thay vào trước;
- dòng in ra **là lệnh** thì ai chạy nó là người dừng: `ps … | awk '{print "kill " $2}' | sh`, `eval "$(…)"`, ghi vào file rồi `sh x.sh` hay `source x.sh`, `… | xargs -I{} echo "kill {}" | sh` (`PidList.areKills`). Chỉ in ra xem thì qua. `awk '{system("kill " $2)}'` và `perl -lane 'kill 9, $F[1] if /x/'` thì tự dừng thứ nó đọc được;
- mẫu trúng **thứ đang chạy thật mà không phải của phiên này** (`RunningPrograms`): mọi phiên Claude, thứ phiên khác đã bật, app và terminal của người ngồi máy, hog. Dòng lệnh mẫu có sẵn không đoán được bên trong dòng thật có gì: mỗi phiên Claude mang theo đường dẫn của mọi thư mục nó được dùng, nên một lần
  `pkill -f "tran|lach.py sau"` để dừng một script đã tắt năm phiên, vì phiên nào cũng đang mở một thư mục tên `tran-…`. Cũng vì vậy mẫu chỉ là đường dẫn thư mục việc của mình thì trúng mọi phiên, và lời khuyên đi kèm không còn bảo làm vậy. Chỉ câu nào dừng theo mẫu mới hỏi nhân (vài trăm tiến trình, vài chục mili giây);
- **của ai** thì theo phiên hay app đầu tiên ở phía trên trong cây tiến trình (`RunningPrograms.owner`). Phiên do chính phiên này mở (`claude -p`) là của nó. hog đứng trên lệnh nó chạy thì bỏ qua, người canh từ ngoài thì theo shell nó canh. Shell trong Terminal có `login` của root đứng giữa, nên tiến trình của root cũng được đọc, chỉ để biết ai đứng trên ai.
  Một app là của người ngồi máy khi trên nó chỉ còn macOS; trình duyệt do một chương trình mở ra, hay chạy không cửa sổ (`--headless`), thì theo chương trình đó, và hỏi ở chính app chứ không ở tiến trình phụ của nó. Thứ **đã mất cha** vẫn mang trong môi trường mã của phiên đã bật nó (`CLAUDE_CODE_SESSION_ID`). Tải lại cửa sổ thì
  phiên đổi số nhưng giữ mã, nên đối chiếu với danh sách phiên đang mở của Claude Code (`~/.claude/sessions`, `SessionBook`) là ra: của phiên khác thì từ chối, phiên đó đã đóng thì không của ai, không do phiên nào bật thì của người ngồi máy. macOS giấu môi trường của chương trình của nó: không đọc được thì không của ai, vì có khi là việc nền của chính phiên này.
  Chỉ đọc đúng hai khoá đó, phần còn lại của môi trường không đi đâu;
- **nêu theo số**: `kill <số>` thì cho qua, trừ khi số đó là HogBar, `hog keeper`, hay một phiên Claude không do phiên này mở. Cả nhóm (`kill -- -<số>`, `pkill -g`) hay mọi con của một tiến trình (`pkill -P <số>`) thì xét từng thứ trong đó: mọi phiên của một trình soạn thảo nằm chung một nhóm với nó. Số đi vòng qua file cũng theo được,
  cả khi dòng này tự ghi (`pgrep … > f; kill $(cat f)`) lẫn khi file có sẵn trên đĩa và chỉ gồm số (`cat`, `head`, `read`, `pkill -F`). `$PPID` trong shell của một phiên là chính phiên đó;
- **nêu theo thứ đang mở**: `kill $(lsof -t …)` theo cổng, thư mục, hay tên chương trình (`-c` khớp phần đầu tên). `lsof -ti:3000` trả về cả hai đầu của mọi kết nối, nên trình duyệt đang mở trang của máy chủ đó cũng trúng; thêm `-sTCP:LISTEN` thì chỉ còn thứ đang nghe, và lời khuyên nói vậy. Theo một thư mục thì trúng mọi phiên đang làm ở đó. Đường dẫn tương đối (`.`, `..`) tính từ chỗ câu lệnh đang đứng.
  Nhiều điều kiện mà không có `-a` thì `lsof` lấy thứ khớp bất kỳ điều kiện nào: `-u me -i :3000` là mọi thứ của người dùng. `lsof -i | grep :3000` thì cổng nằm trong danh sách của `lsof` chứ không ở dòng lệnh của ai, nên hỏi theo cổng, và cổng nói rõ hơn cột tên (`awk '$1=="node" && /:3000/'`). `lsof -c ^node` là mọi thứ trừ `node`. `fuser -k` cũng vậy. Chỉ câu nào có `lsof`
  đi tới `kill` mới hỏi cổng và thư mục làm việc của các tiến trình (`ProcessReader.opened`);
- lấy hết thay vì đúng thứ mình bật: `docker stop $(docker ps -q)`, `docker system prune`, `orbctl reset`, `simctl shutdown all`, `adb kill-server`, `tmux kill-server`, `launchctl bootout gui/<uid>`. Nêu đúng của mình thì được: `docker container prune --filter label=web-app`, `supabase stop --project-id … --no-backup`. Nhãn mà công cụ gắn cho mọi thứ nó bật (`com.docker.compose.project`) thì phải nói rõ của dự án nào (`=<tên>`); lọc theo tuổi, theo trạng thái, hay theo phần đầu tên mà công cụ đặt cho mọi thứ của nó (`name=supabase_`) thì vẫn là của mọi người;
- các lệnh trên nằm trong chương trình Python, Node, Perl, Ruby hay AppleScript viết ngay trên dòng (`python3 -c`, heredoc), khi được gọi thật (`os.system(…)`), không phải chỉ nhắc tên. hog đọc từ đầu tới cuối, tách chuỗi, chú thích và biểu thức chính quy ra khỏi mã (`ForeignCode`), nên một script viết ra script khác thì qua; lời gọi nằm trong `${…}` của chuỗi thì vẫn thấy. Đọc tới cuối mà còn lẻ một dấu nháy (biểu
  thức chính quy của Perl có nháy bên trong là hay gặp nhất) thì không chắc đâu là chuỗi nữa: chỗ nào trông như lời gọi cũng tính. Perl và Ruby cũng vậy khi thứ nằm giữa hai dấu lại đọc ra như câu lệnh (`; system(…`), vì một dấu của chúng có nhiều nghĩa. Tên được gán một chuỗi hay một danh sách chuỗi viết sẵn rồi đem chạy (`c = "…"; os.system(c)`) thì xét mọi giá trị nó từng được gán; thứ phải tính mới ra (ghép, `.replace`, thuộc tính) thì không theo, file mã cũng không đọc. Tên có chỗ nào bị nối thêm hay sửa (`c += …`, `c.push(…)`, `c[0] = …`, `c = [*c, …]`) thì bỏ hẳn: phần nối có thể chính là thứ làm nó vô hại, và từ chối oan tệ hơn bỏ sót. `x.exec(c)`, `x.run(c)` của JavaScript chỉ tính khi `x` là `child_process`. Trong `python3 tool -c …` thì `-c` là của `tool`, không phải mã. Số viết thẳng trong `os.kill(…)`, `process.kill(…)` được xét như `kill <số>`; `os.killpg(…)` và số âm là cả nhóm, xét như `kill -- -<số>`; mã tự gọi `pgrep` hay `ps` rồi `kill` thứ nó tìm được thì danh sách đó coi như đi tới `kill`, trừ khi thứ bị dừng là con của chính nó (`p.pid`) hay một số lấy từ file, tham số, biến môi trường: khi đó danh sách chỉ để xem. Số đi qua tên cũng được lần theo, tối đa bốn bước (`pid = p.pid`, `for q in mine:`, `ids.forEach(q => …)`, `ForeignCode.isKnownToIt`); tên nào có dù chỉ một nguồn không rõ thì vẫn tính là lấy từ danh sách. File do chính mã đó ghi danh sách vào thì không được miễn; `child.kill()` là con của chính nó, tín hiệu 0 chỉ là hỏi còn sống không (`pkill -0` cũng vậy). Tìm dấu đóng không thấy thì không tìm lại mãi:
  mỗi đoạn mã có một mức, nên 100 KB dấu lẻ cũng xong trong vài chục mili giây;
- các lệnh trên trong heredoc đưa cho lệnh đứng sau vỏ hàng (`hog run -- bash <<'E'`). Chỉ xét xem nó dừng gì: thứ nó dựng thì chính `hog run` cũng không thấy, nên phải nói bằng `--when-away`;
- cờ sau mẫu; chỉ nêu người dùng mà không có mẫu (`pkill -u "$(id -u)"`, `killall -u $USER`), hoặc mẫu là một biến chưa biết giá trị; `pkill -v`; `kill -1` cho tất cả;
- danh sách tiến trình quá rộng **đi tới** `kill`: `kill $(pgrep node)`, `PIDS=$(pgrep -f node); kill $PIDS`, `ps aux | grep node | awk … | xargs kill`, `while read p; do kill $p; done`. `pgrep` tự nó chỉ liệt kê: `kill 123; pgrep -fl node` thì cho qua;
- `shutdown` / `reboot`, `osascript … quit` (chữ chỉ để hiện ra, như `display notification "restart xong"`, thì không tính), dừng chính hog.

Một biểu thức chính quy đọc được cùng một đoạn theo hai cách thì mỗi đoạn như vậy làm nó lâu gấp đôi: 18 chuỗi trong một câu `awk` từng làm cửa hết 5 giây mà không trả lời. Nên mọi biểu thức trong mã đều được thử với chuỗi cố ý làm khó (`PatternTests`), viết thêm cái mới thì tự được thử.

Dòng lệnh lồng nhau thì các hàm đọc nó gọi lại chính mình, mỗi tầng tốn thêm ngăn xếp. Luồng đầu của một chương trình có 8 MB cho việc đó, luồng khác chỉ nửa MB, và hết là cả chương trình sập. Nên ở luồng hẹp thì việc đọc có luồng riêng đủ chỗ (`OwnStack`).

Nằm trong script, `eval`, hàm hay sau `&` cũng vậy; lời từ chối nói rõ nằm trong script nào. Riêng việc dừng chính hog thì bộ cài và bộ gỡ của nó được phép, script khác thì không.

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
