# hog — design system

Nguồn sự thật cho giao diện của hog (app thanh menu `HogBar`). Bố cục: **B — Kết luận trước, bản 2** (chủ dự án chọn và duyệt
2026-10-27) · bản mẫu bố cục: [compact/screens.html](compact/screens.html) · ảnh app thật: [compact/app/](compact/app/).
Thay cho hướng "Ô đo và thanh RAM" của giai đoạn 1 (2026-10-26). Chất liệu: **Liquid Glass của macOS 26+**, hướng **A — Khối kính**
(chủ dự án chọn 2026-10-27; bản mẫu [liquid-glass/a-glass-modules.html](liquid-glass/a-glass-modules.html)). hog cần macOS 26 trở lên.

Brief của chủ dự án, nguyên văn: *"nhìn vào thì sẽ xem được cái gì đang chạy và tiêu tốn tài nguyên máy như thế nào … sau đó có kết
luận và gợi ý tắt những tiến trình nặng hoặc idle, giao diện phải tối ưu UI/UX thay vì hiển thị nhiều chữ lên màn hình, khi nào action
vào thì mới show thông tin ra"* · *"mở hog sẽ biết được cái gì đang chạy (có thể nói rõ dự án nào đang chạy) … hog vẫn liệt kê đầy đủ
các tiến trình"* · *"có thể làm UI giống với macos luôn được không"* · *"mình thấy giao diện giống macos rồi mà có vẻ là macos cũ, mac mình đang là
macos 27"*.

## Nguyên tắc

1. **Kết luận trước, chi tiết khi bấm.** Màn chính chỉ có: trạng thái máy, 3 số, việc nên dọn, cái gì đang chạy. Lý do, giải nghĩa, từng
   tiến trình chỉ hiện khi bấm.
2. **Theo dự án.** "Đang chạy" gom theo dự án người dùng đang làm (mọi tiến trình của dự án đó), rồi tới app, rồi "Khác".
3. **Lời thường.** Không thuật ngữ ở màn chính ("Tràn ra ổ đĩa", không "swap"; "CPU đang bận"); thuật ngữ và tên trong Activity Monitor nằm
   trong phần giải nghĩa.
4. **Giao diện gốc macOS 26+.** Thành phần của hệ thống, không tự vẽ: kính của `MenuBarExtra`, khối kính `glassEffect` trong một
   `GlassEffectContainer`, nút kính (`.glass`, `.glassProminent`), góc bo đồng tâm (`ConcentricRectangle`), SF Symbols, `Gauge`,
   `Toggle(.checkbox)`, popover, icon thật của app (`NSWorkspace`). Không giả kính bằng màu hay blur. Màu ngữ nghĩa của hệ thống theo màu
   nhấn, sáng/tối, "Tăng tương phản" và "Giảm trong suốt" của máy.
5. **Không truyền nghĩa chỉ bằng màu.** Trạng thái có chữ (+ biểu tượng ⚠ khi không ổn); lý do dọn có chữ; cổng an toàn có biểu tượng
   ✓ / ? / ✕ + chữ.
6. **Đầy đủ nhưng không ồn.** Mọi tiến trình đọc được đều có trong "Tất cả" (tìm được); cùng tên trong một nhóm gộp một dòng `×N`; app
   nhỏ gộp vào "Khác".

## Token (`Sources/HogBar/Theme.swift`)

| Token | Giá trị | Dùng cho |
| --- | --- | --- |
| Khoảng cách | 4 · 8 · 12 · 16 | lề trong, khoảng giữa khối |
| `rModule` | 18, đồng tâm với góc menu (`Theme.moduleShape`) | khối kính kiểu Trung tâm điều khiển (`.module()` = `glassEffect(.regular)`) |
| `rSheet` | 24 | hộp xác nhận (kính) |
| Nút | `.glassButton()` = `.glass`; `.glassButton(prominent: true)` = `.glassProminent` (màu nhấn, `.tint(.red)` khi dừng thật) | mọi nút; nút tròn ở chân (`buttonBorderShape(.circle)`) |
| Ô tìm | `.searchField()` = viên kính | trang "Tất cả" |
| Dòng | `.hoverRow()`: sáng lên khi rê chuột, góc 8 | `GroupRow`, `EntryRow`, "Tất cả N tiến trình" |
| Rộng menu | 340 pt | |
| Màu trạng thái | `.green` ổn · `.orange` hơi nặng / nóng · `.red` nặng | vòng RAM (theo **áp lực bộ nhớ**, không theo %), tiêu đề trạng thái, số đáng lo |
| Lý do dọn | `.orange` rảnh · `.red` ăn nhiều / lỗi | nhãn tròn trong "Nên dọn" |
| Chữ | `.title3.semibold` tiêu đề · `.headline` đầu mục · `.callout` thân · `.caption` phụ; số `monospacedDigit` | |
| Dự án | `.tint` (màu nhấn của máy): biểu tượng `folder.fill`, nhãn "dự án" | |
| Chưa rõ | `questionmark.circle` `.orange` | thứ không có trong danh mục, không thuộc app, không phải công cụ macOS, từ 20 MB, đã chạy từ 10 giây (lệnh chớp nhoáng không hiện) |

## Component (`Sources/HogBar/Components.swift`, `Pages.swift`)

| Component | Là gì | Bấm |
| --- | --- | --- |
| `StatusHeader` | `Gauge(.accessoryCircularCapacity)` "73% RAM" + "Máy ổn / hơi nặng / nặng / nóng" + một dòng | vòng → giải nghĩa RAM (kèm phần đã nén) |
| `MetricChip` ×3 | CPU đang bận · Tràn ra ổ đĩa · Nhiệt. Ô Nhiệt: số là °C trung bình các nhân CPU (SMC), màu theo `thermalState` của macOS (bình thường/ấm = màu chữ thường, nóng = cam, rất nóng = đỏ), nhãn "Nhiệt · quạt 67 %" / "Nhiệt · quạt đứng" / "Nhiệt · nóng" hoặc "rất nóng" (macOS báo nóng — chữ của macOS, khớp với số; "có thể giảm tốc" không vừa ô, nằm trong giải nghĩa) / máy không quạt: chữ của macOS; chip chưa có bảng khoá → số là chữ của macOS như cũ, nhãn "Nhiệt" | → popover giải nghĩa (thay các nút `?` cũ): tên · là gì · "Đọc thế nào" · "Nên làm gì" · "Lúc này" (số đo kèm theo, nếu có), mỗi phần `Points`; ô Nhiệt kèm CPU trung bình/nóng nhất, GPU, từng quạt, nguồn "cảm biến không chính thức" |
| Khối "Nên dọn" | `CleanupRow`: ô chọn (hoặc ✋ khi chỉ đóng tay) · tên · dự án · `ReasonTag` · RAM · ›; nút "Dọn N thứ" | cả dòng → `EntryPage` của thứ đó (container không có dòng → hộp dừng); "Dọn N thứ" → `BatchSheet` |
| `GroupRow` | mũi tên · icon (app thật / `folder.fill` / hệ thống) · tên · tóm tắt · RAM · CPU | mở/gập từng thứ (`EntryRow`); mỗi lúc chỉ mở một nhóm — mở nhóm mới thì nhóm cũ gập lại (chủ dự án 2026-10-27) |
| `EntryRow` | tên · `?` nếu chưa rõ · cổng · `×N` · nhãn · RAM · CPU. Nhãn (`SafetyTag`, chỉ từ kết luận hog đã có, mạnh nhất thắng khi dòng gộp nhiều tiến trình): **đừng tắt** (đỏ, bảo vệ cứng) > **tắt vô ích** (xám, danh mục `respawns: by-parent`, trừ thứ mồ côi) > **đang dùng** (xanh dương, bảo vệ mềm) > **có thể tắt** (xanh lá, mục "Nên dọn" được tick sẵn); mục "Nên dọn" khác giữ lý do ("rảnh 4 giờ"); không có kết luận → không nhãn | → `EntryPage` |
| `EntryPage` | tên · thuộc đâu · **là gì** (`Points`: một ý → đoạn, nhiều ý → gạch đầu dòng) · số đo + **Lệnh** (đã làm sạch như "Chép thông tin", chụp gửi được) · **Vì sao nên dọn** (khi có đề xuất) và **Nếu dừng** (mọi trang: nhãn mức độ + câu nghĩa của nhãn + "tắt thì sao" của danh mục, hoặc "hog chưa biết…"; mỗi phần một tiêu đề `Part`, nội dung `Points`) · "Chép thông tin" **chỉ khi hog chưa rõ** thứ đó (thứ đã biết thì câu "là gì" đã giải thích, không có gì để hỏi — chủ dự án 2026-10-27), "Dừng…"/"Cách đóng" (không có ở dòng `×N`) | |
| `AllPage` | ô tìm + mọi nhóm, mọi thứ; "macOS và hệ thống" → Đo chi tiết | |
| `BatchSheet` / `StopSheet` | hộp nền đặc của cửa sổ, kính chỉ ở viền (`rSheet`), trên nền tối mờ 40 %, nằm **ngoài** `GlassEffectContainer` của trang (kính trong suốt và hoà với khối phía sau làm chữ đè lên nhau — chủ dự án 2026-10-27); tiêu đề có RAM lấy lại; từng thứ: an toàn / hỏi trước (kèm lý do của cổng) / bị chặn | |
| `Footer` | giờ quét · RAM của hog · `arrow.clockwise` · `gearshape` | |

### Con mèo trên thanh menu (`CatIcon`, `CatRunner`)

Chủ dự án 2026-12-24: *"sửa lại thành 1 con mèo chạy nhé, máy nhẹ thì mèo chạy chậm, máy nặng thì mèo chạy nhanh theo kèm đổi màu nếu đạt cực đại của tài nguyên máy và không nhận
thêm tiến trình mới, phía trên đầu của mèo sẽ có badge theo số lượng queue đang có"*.

| Nhìn thấy | Nghĩa |
| --- | --- |
| Chạy chậm → nhanh (0,55 → 2,75 sải mỗi giây) | tải máy: thứ căng hơn giữa CPU cả máy và RAM (`MachineLoad`, làm mượt 3 s) |
| Đỏ | hog không nhận thêm lệnh nặng nào, hoặc macOS báo rất căng / rất nóng; giữ 3 s mới đổi để không nhấp nháy |
| Cam | macOS báo nóng. macOS báo căng bộ nhớ thì hog thôi nhận lệnh nên mèo đã đỏ; cam vì bộ nhớ chỉ còn lúc tạm ngưng điều phối |
| Số trên đầu | số lệnh đang chờ; 0 thì ẩn, quá 9 là "9+". Có số thì mèo thu nhỏ một chút để đầu không bị che |

- Vẽ bằng mã theo nhịp phi, không dùng hình của ai; đơn sắc theo thanh menu sáng / tối. 8 dáng mỗi sải lúc chậm, bớt dần còn 4 lúc nhanh, để hình đổi tối đa khoảng 11 lần mỗi giây.
- Chuyển động là **một** hoạt hình của Core Animation trên lớp nằm trên nút: máy chủ cửa sổ lật dáng, hog không làm gì giữa hai lần đọc. Đo bản phát hành trên M1 Pro (% một nhân):

  | Cách | App, chậm nhất | App, nhanh nhất | Máy chủ cửa sổ tốn thêm, nhanh nhất |
  | --- | --- | --- | --- |
  | Đổi ảnh của nút theo nhịp (không dùng) | 5 | 15–17 | chưa đo |
  | Hoạt hình, 22 hình / giây (không dùng) | 0–0,07 | 0–0,07 | 1,3–3,6 |
  | **Hoạt hình, ≤ 11 hình / giây** | **0,03** | **0,03–0,07** | không phân biệt được với nhiễu (−0,6 đến +0,4) |

- Nút và cách mở menu từ thông báo lấy qua cửa sổ của `MenuBarExtra`, không có API công khai (macOS 27 mở menu bằng "phiên giao diện" của mục thanh menu, `performClick` không còn tác dụng). Bản macOS
  sau không cho nữa thì còn mèo đứng yên đúng màu + số, và bấm thông báo không mở menu; mọi thứ khác vẫn chạy.
- Màn hình phụ hiện ảnh chụp của nút nên mèo ở đó đứng yên, số và màu vẫn đúng.
- "Giảm chuyển động" bật, màn hình tắt hoặc khoá: mèo đứng yên. Tắt / bật chạy và đổi màu trong Cài đặt.

### "Lệnh của Claude" (`QueueModule`, `QueueRow`, `QueuePage`)

Đứng trên "Nên dọn", chỉ hiện khi có điều để nói: có lệnh trong hàng, hết chỗ (lý do mèo đỏ), hoặc đang tạm ngưng điều phối. Đã hiện thì ở lại tới khi đóng menu, để lệnh cuối chạy xong
không làm cả trang nhảy dưới con trỏ. Mỗi dòng: trạng thái · làm gì bằng lời thường (`CommandWords`) · ở đâu, bao lâu · RAM. Bấm vào mới hiện cả lệnh, lý do và nút; mỗi lúc mở một dòng.

| Trạng thái | Biểu tượng | Nút |
| --- | --- | --- |
| Tạm dừng (đứng đầu) | `pause.circle.fill` cam | trái: Dừng hẳn… · phải: **Chạy tiếp** |
| Đang chạy | `play.circle.fill` xanh | trái: Dừng… |
| Đang chờ | số thứ tự | trái: Huỷ · phải: **Chạy trước**; dòng đầu hàng là **Chạy ngay**; đã bấm thì nút mất, câu dưới nói còn thiếu bao nhiêu RAM |

- Danh sách tự đổi mỗi giây, kể cả đúng lúc người dùng bấm, nên chỗ của nút là luật chứ không phải bố cục (`QueueButton`, `QueueLocks` ở HogCore): nút phá huỷ luôn ở bên trái, bên phải chỉ có
  Chạy tiếp / Chạy trước; trạng thái hoặc thứ tự của dòng vừa đổi thì mọi nút của dòng khoá 1 giây.
- Dừng làm mất việc dở nên hỏi lại một bước bằng hộp chung của app (`QueueStopSheet` trong `Sheet`, nút đỏ chỉ có ở đó). Huỷ lệnh đang chờ thì không hỏi: chưa chạy gì.
- Tạm ngưng điều phối lúc còn lệnh chờ hoặc tạm dừng cũng hỏi lại (`QueueOffSheet`), nói rõ mấy lệnh sẽ chạy ngay; không còn lệnh nào thì tắt luôn.
- Tên lệnh là lời Claude mô tả thì ghi "Lời mô tả của Claude: …" bằng chữ thường; chữ máy (`monospaced`) chỉ dành cho lệnh thật.
- Phần nền tắt: nói cách bật lại (khởi động lại máy, vẫn tắt thì chạy lại bộ cài). Lệnh do phần nền canh khi đó không có nút dừng vì không ai nghe; đang tạm dừng thì vẫn cho chạy tiếp được.

- Đầu khối (`QueueState`): "Còn chỗ cho 4,6 GB nữa" (xám), hoặc vì sao hết chỗ (đỏ): "Chưa đủ RAM cho lệnh nặng mới", "CPU đang kín…", "Ổ đĩa sắp đầy…", "Hết chỗ…". Không viết "máy đầy": hàng
  chừa sẵn RAM cho máy, nên máy vẫn ổn mà hog đã thôi nhận. Đang tạm ngưng (cam): còn bao nhiêu phút + nút "Bật lại".
- Đọc và ghi hàng chờ đều ngoài luồng chính, không liệt kê tiến trình (macOS có lúc treo việc đó cả phút khi máy nghẽn). Lần quét đầu chưa xong thì mục này vẫn hiện, vẫn dừng được lệnh.
- Bấm nút xong, chỗ của nút hiện "Đang dừng…" / "Đang huỷ…" cùng chiều cao, không nhảy bố cục. Không gửi được, hoặc 15 s sau lệnh vẫn chưa làm theo: báo ở `ToastBar`. Hơn 5 lệnh thì "Xem cả N lệnh" mở trang riêng.
- Thông báo của macOS khi hog tự tạm dừng, dừng hẳn, hoặc chặn một lệnh (người bấm dừng thì không báo lại); bấm vào thì mở menu. Tiêu đề là loại việc + dự án ("Chạy test · web-app"), nội dung là một
  câu cho người đọc, theo mã lý do `why` của nhật ký, không bao giờ in `note` (lời dặn Claude). Luật ở `QueueDigest`: tối đa mỗi 10 s một thông báo, gộp những gì xảy ra từ lần trước; một lệnh báo tạm
  dừng, hay cùng một lệnh bị chặn, chỉ báo một lần trong 10 phút; mã định danh cố định theo lệnh + loại nên tin mới thay tin cũ. Chưa được macOS cho phép thì tin nằm chờ, không mất.

## Luật dùng

- Menu không cao hơn màn hình: `CappedColumn` cho trang (`Scrolls`) cuộn khi không đủ chỗ, `ToastBar` ở trên và chân trang ghim lại.
- `ToastBar`: kết quả của lần bấm gần nhất, ở đầu mọi trang; ✓ khi được, ⚠ khi không được.
- Thứ đổi mỗi giây nằm trong `QueueBoard`, chỉ phần hiện lệnh theo dõi nó; trang khác không vẽ lại mỗi giây. "Mở cùng máy" hỏi macOS lúc mở Cài đặt.
- Menu đóng: **con mèo chạy** (mục trên); hog chỉ đọc hàng chờ, RAM, CPU, nhiệt mỗi 2 s. Mở menu: hiện lần quét gần nhất ngay, quét lại nền (vòng quay
  nhỏ ở chân); hàng chờ đọc mỗi giây.
- Trạng thái: nặng = áp lực đỏ hoặc nhiệt rất nóng; hơi nặng = áp lực vàng; nóng = nhiệt nóng; "ổn, CPU bận" = CPU cả máy ≥ 80 %.
  Dòng phụ: lý do khi không ổn; khi ổn là việc nên làm ("2 thứ nên dọn · lấy lại 683 MB") hoặc "Không có gì cần dọn".
- "Nên dọn": có thể tắt (chọn sẵn), hỏi trước và ăn nhiều (chưa chọn); thứ chỉ đóng tay (phiên Claude) có "Cách đóng" thay ô chọn.
  Lý do tối đa 3 chữ ("chạy 3 giờ", "22 % CPU", "hay bị sập"). Không đưa vào thứ mà app cha bật lại ngay (`respawns: by-parent`, trừ
  `may-stop`): tắt không lấy lại được gì (chủ dự án 2026-10-27, tiến trình GPU của VS Code nằm trong "Nên dọn").
  Không có gì → không có khối. Chỉ có thứ đóng tay → không có nút "Dọn".
- "Dọn N thứ": một hộp xác nhận cho cả nhóm; mỗi thứ vẫn qua đủ cổng an toàn; thứ bị chặn được liệt kê nhưng không chạy; buộc tắt
  (SIGKILL) không bao giờ nằm trong nhóm — phải mở riêng.
- "Đang chạy" ở màn chính: tối đa 5 nhóm (dự án và app, không gồm "Khác"/hệ thống), rồi "Tất cả N tiến trình".
- Dòng trong nhóm app bỏ tên app ở đầu ("Helper (Renderer)" dưới "Google Chrome"); tên dài cắt ở cuối dòng. Ô tìm khớp cả
  tên nhóm + tên dòng ("chrome helper" vẫn ra).
- CPU ở mọi dòng là **% của cả máy**, đỏ từ 50 % (cộng lại ra "CPU đang bận"), không phải % một nhân như Activity Monitor.
- "Chưa đo được" (Docker tắt, VS Code không trả lời…) nằm trong Cài đặt, không ở màn chính của app; CLI in một dòng ở cuối.
- "Dọn N thứ" ở màn chính là nút kính màu nhấn (chỉ mở hộp xác nhận); nút "Dọn"/"Dừng" trong hộp mới tô đỏ — đó mới là lúc dừng thật.
- Ảnh `HogBar --render` (off-screen) **không vẽ được kính** — bộ ghép hình của macOS vẽ nó. Khi render, `Theme.offscreen` thay kính bằng
  nền phẳng và nút kính bằng nút viền, nên ảnh trong [compact/app/](compact/app/) chỉ để xem **bố cục**; chất liệu thật xem trên app.
- Chuỗi hiển thị lấy từ HogCore (`Overview`, đã theo `vi`/`en`); nhãn của app có đủ hai ngôn ngữ.
