# hog — design system

Nguồn sự thật cho giao diện của hog (app thanh menu `HogBar`). Bố cục: **Bốn câu hỏi, một trang** (chủ dự án duyệt 2026-12-25), thay cho
"B — Kết luận trước" (2026-10-27). Chất liệu vẫn là **Liquid Glass của macOS 26+**, hướng **A — Khối kính** (chủ dự án chọn 2026-10-27;
bản mẫu [liquid-glass/a-glass-modules.html](liquid-glass/a-glass-modules.html)). hog cần macOS 26 trở lên. Ảnh app thật: [menu/](menu/).

Brief của chủ dự án (2026-12-25), nguyên văn: *"giao diện của trước kia nó không còn phù hợp với chức năng hiện tại rồi, nó quá rối thông tin, cái
mình cần là biết máy mình đang chạy những gì tốn bao nhiêu tài nguyên, hàng đợi còn bao nhiêu tiến trình, các tiến trình đó là gì, có thể ưu
tiên chạy cái nào trước trong queue, nên dọn những tiến trình nào mồ côi mà đang chiếm tài nguyên … giao diện phải dễ dùng và tập trung vào nhu
cầu thực tế"* · *"dùng từ ngữ đúng chuyên ngành nhưng diễn giải cho dễ hiểu"*.

Mở menu ra là trả lời được, theo thứ tự từ trên xuống:

1. Máy đang chạy những gì, mỗi thứ tốn bao nhiêu (khối **Đang chạy**).
2. Queue còn mấy job, là job gì, của dự án nào, vì sao chờ, ai đang giữ chỗ (khối **Queue**).
3. Muốn job nào chạy trước thì bấm vào đâu (nút cuối dòng của job đang chờ).
4. Có gì để không đang chiếm máy, dọn thì mất gì (khối **Nên dọn**).

## Nguyên tắc

1. **Một trang, ba khối, theo đúng thứ tự bốn câu.** Phần đầu (câu trạng thái + ba ô số) và thanh nhảy **ghim**; chỉ ba khối cuộn. Không dùng
   tab: đổi tab làm chiều cao menu nhảy. Thanh nhảy cho thấy tổng (số job chờ, số thứ nên dọn) kể cả khi danh sách dài.
2. **Mỗi dòng một kết luận, chi tiết sau một chạm.** Dòng chính: tên, số, một nhãn khi đáng để ý. Lệnh đầy đủ, thư mục, PID, phép tính vì sao
   chờ, dọn thì mất gì: nằm trong phần mở ra dưới dòng. Mỗi khối mỗi lúc mở một dòng.
3. **Đúng thuật ngữ, kèm một câu diễn giải.** process, orphan, swap, footprint, memory pressure, queue, PID: gọi đúng tên. Câu diễn giải nằm ở
   phần mở ra hoặc tooltip, không chen vào con số.
4. **Một thước đo RAM.** Ô RAM ghi số queue dùng để quyết ("RAM khả dụng 6,2 / 16 GB"); mọi chỗ khác dùng cùng từ "khả dụng" và cùng số đó.
   "Memory Used" của Activity Monitor chỉ có trong phần giải thích.
5. **Số cộng ra đúng, mỗi loại số một cách viết.** Số **đo được** (một process, một dự án, swap) viết như Activity Monitor: 1 GB = 1024 MB, "717 MB", "1,5 GB", tròn thì "8 GB" chứ không "8,0 GB", nhiều nhất ba chữ số
   (`Format.gb`, `Format.bytes`). Số **của queue** (xin, còn nhận được, thiếu, hạn mức) luôn là phần mười GB: "0,6 GB" (`MenuText.gb`), nên có 0,9 GB và thiếu 0,6 GB cộng lại đúng 1,5 GB đang xin. Cột CPU cộng lại bằng ô CPU của
   lúc quét; sau đó ô CPU đi theo từng giây như queue, cột đứng yên tới lần quét sau; "thiếu X" = cần − có, làm tròn một chỗ duy nhất (`MenuRoom.shown`). HogCore tính (`MenuModel`, `MenuRoom`), giao diện chỉ vẽ.
6. **Cam và tam giác cảnh báo chỉ khi có việc nên làm.** Máy chạy hết công suất vì chủ máy muốn vậy thì vẽ trung tính (`MenuStatus.Tone.working`
   ⇒ `calm`): biểu tượng đồng hồ, chữ thường, thanh và nhãn màu xám. Cam khi có thứ nên dọn giúp được việc đang chờ; đỏ khi RAM dưới mức an toàn.
7. **Job của người ngồi máy thấy ngay bằng mắt.** Cả dòng trên nền màu nhấn, số thứ tự tô đặc, nhãn "Của bạn"; dòng "Session của bạn" cho biết
   hog có thấy phiên đó. Máy không khai phiên tự chạy (`unattended` trống) thì không có khái niệm này, không vẽ gì.
8. **Mỗi lúc chỉ hiện nút dùng được**, một chạm cho việc hay làm; thứ làm mất việc thì hỏi lại một câu, nói rõ mất gì.
9. **Không giật** (mục riêng bên dưới).
10. **Giao diện gốc macOS 26+.** Kính của `MenuBarExtra`, khối kính `glassEffect` trong một `GlassEffectContainer`, nút kính (`.glass`,
    `.glassProminent`), SF Symbols, `Toggle(.switch)`, icon thật của app. Không giả kính bằng màu hay blur. Màu nhấn theo máy.
11. **Không truyền nghĩa chỉ bằng màu.** Trạng thái có chữ và biểu tượng; job của bạn có nhãn; đang chạy / đang nghỉ khác nhau ở hình trong vòng tròn.

## Token (`Sources/HogBar/Theme.swift`)

| Token | Giá trị | Dùng cho |
| --- | --- | --- |
| Khoảng cách | 4 · 8 · 12 · 16 | lề trong, khoảng giữa khối |
| Rộng menu | 360 pt | |
| `rModule` | 18, đồng tâm với góc menu | khối kính (`.module()`) |
| `rTile` · `rRow` | 12 · 9 | ô số (`.tile()`) · nền dòng, khung lý do |
| `rSheet` | 24 | hộp hỏi |
| `rowOne` · `rowTwo` · `rowSoft` | 32 · 44 · 24 pt | dòng một hàng chữ · hai hàng chữ · dòng hệ thống. Đặt bằng `frame(height:)`, không `minHeight` |
| `colRam` · `colCpu` · `colUsed` · `colTime` · `slot` | 62 · 46 · 54 · 42 · 80 pt | khung rộng cố định của số và của nút cuối dòng, căn phải |
| `indent` | 28 pt | phần mở ra thụt vào dưới chữ của dòng |
| Mức (`Theme.Level`) | `ok` xanh · `mid` xám · `warn` cam · `crit` đỏ | chữ nhãn, thanh. Xanh / cam / đỏ là màu **chữ**, đậm hơn màu hệ thống ở nền sáng để đủ tương phản trên kính. `calm` biến `warn` thành xám |
| Màu nhấn | của máy, đã chỉnh cho đọc được: `Theme.accentInk` (chữ, icon, viền), `Theme.accentFill` (nền dưới chữ trắng); màu gốc chỉ còn ở nền dòng "Của bạn" (13 %) | "Tất cả … process", "‹ Quay lại", icon của "Session của bạn", ô số đang mở · nhãn "Của bạn", số thứ tự, số trên thanh nhảy, nút chính |
| Chữ | `.title2.semibold` câu trạng thái · `.title3.semibold` số ở ô · `.headline` đầu khối · `.body.medium` tên dòng · `.callout` thân · `.subheadline` dòng phụ · `.caption.semibold` nhãn; mọi số `monospacedDigit` | |

## Component

| Component | Là gì | Bấm |
| --- | --- | --- |
| `StatusLine` | biểu tượng trong vòng tròn + câu trạng thái + một dòng phụ (luôn một dòng) | — |
| `MeterTile` ×3 (`Shares` 1,25 : 1 : 1) | RAM khả dụng · CPU · Swap: nhãn, chữ mức, số, thanh | mở phần giải thích ngay dưới ba ô (viền màu nhấn ở ô đang mở) |
| `JumpBar` | Đang chạy · Queue *n* · Nên dọn *n*; số của Queue tô màu nhấn khi có job của bạn đang chờ | cuộn tới khối đó. Chữ luôn chiếm chỗ của kiểu đậm, số luôn chiếm chỗ hai chữ số: bấm hay thêm job đều không làm chữ xê |
| `ModuleHead`, `SubHead` | tên khối + một điều về cả khối ("3 chạy · 7 chờ", "còn nhận được 1,2 GB") | — |
| `ColumnHeads` | đầu cột RAM / CPU, cột đang xếp có ▾ | xếp danh sách theo cột đó |
| `UsageLine` (32) | ▸ · icon · tên · nhãn (không đủ chỗ thì một chấm cùng màu: tên không bao giờ bị nhãn làm cắt) · RAM + thanh tỉ lệ so với cả máy · CPU | mở: gồm những gì (`PartLine`), nên hiểu sao, nút "Dọn" khi dọn được |
| `SoftLine` (24) | "macOS và hệ thống", "Chưa gán được": chữ nhạt, không mở được | tooltip nói đó là gì |
| `MoreLine` | "Tất cả N process" · "N nhóm khác · RAM · CPU" | trang Tất cả |
| `YoursLine` | "Session của bạn" + đang có gì trong queue | — |
| `JobLine` | đang chạy (32): ▶ · tên · "Của bạn" · RAM đang dùng · m:ss. Đang nghỉ / đang chờ (44): ⏸ hoặc số thứ tự · tên / dòng phụ · khe cuối dòng (`WaitSlot`). Job để lúc vắng máy (`untilAway`) đứng cuối, không số: mặt trăng trong vòng tròn, "chờ lúc vắng máy" | mở: Việc, Lệnh, Thư mục, PID, phép tính, nút bỏ / dừng |
| `WaitSlot` | mỗi lúc đúng một thứ, cùng một chỗ rộng 80: nút ("Chạy ngay", "Chạy trước", "Chạy tiếp") · "Thiếu X" · "Chờ CPU" / "Chờ lượt" · "Đang vào" · đang gửi yêu cầu. Job đang bị dừng, do vừa bấm hay do hog tự dừng: "Đang dừng…" ở đúng chỗ hai con số, không còn nút nào, và nó vẫn nằm trong "Đang chạy" chứ không phải "Đang nghỉ" | |
| `ShortCard` | dưới job chỉ chờ RAM: thanh còn nhận được / cần, một câu, và thứ dọn một lần là đủ kèm nút "Dọn" | dọn |
| `Banner` | lý do chung của cả hàng chờ, chữ đầu đậm; ngay dưới đầu khối Queue: queue không đọc được, số đứng yên, hoặc hog keeper không chạy (`QueueTrouble`) | — |
| `CleanLine` (44) | tên · nhãn ("0 client", "orphan") / vì sao · đang giữ bao nhiêu · nút "Dọn" | dòng: mở ra là gì, dọn thì mất gì, PID. Nút (`CleanButton`): dọn; đang dọn thì "Đang dọn…" thế chỗ con số và nút. Thứ hog không tự đóng được (Claude session, cửa sổ): nút "Cách đóng" |
| `NoticeLine` (44) | thứ chiếm máy mà không dọn được (Spotlight): tên · nhãn / dòng phụ · số đo | mở: là gì, vì sao không dọn được, cách bớt, "Mở Settings" |
| `DetailBox`, `KeyValues`, `Rich` | phần mở ra dưới dòng; tên–giá trị; câu có phần in đậm (`MenuPoint.lead`) | chữ chọn được để chép |
| `AskCard` trong `Sheet` | hộp hỏi: tiêu đề, các ý "**Mất:** …", "Thôi" / nút đỏ. Thứ chỉ người dùng đóng được: chỉ có "Đóng" | nút đỏ chỉ có ở đây; bấm ra ngoài thẻ là đóng, không bao giờ là đồng ý |
| `ToastBar` | kết quả lần bấm gần nhất, vẽ đè phía trên chân trang, tự tắt sau 3,6 giây | không nhận chuột: cú bấm rơi vào dòng bên dưới |
| `MenuFoot` | "Cập nhật hh:mm:ss" · Quét lại · Cài đặt | |
| `PageHead` | đầu các trang con: "‹ Quay lại" bên trái, tên trang bên phải | |
| `AllPage` | ô tìm + mọi nhóm với cùng `UsageLine`; dòng con mở `EntryPage` của process đó | |
| `EntryPage` | chi tiết một process, "Chép thông tin", "Dừng…" (chỉ vào từ trang Tất cả) | |
| `StopSheet` | hộp hỏi khi một cổng an toàn cần câu trả lời, hoặc khi dừng từ trang process: cùng `AskCard`, chữ ở `MenuText.stop`. Thuộc ai, để ý gì, hog thấy gì, nếu dừng thì sao. Cổng nào chặn thì chỉ nói vì sao, không có nút dừng. Cổng đã qua thì không liệt kê: không có gì để quyết | |
| `SettingsPage` | `SettingRow`: Queue, orphan nhỏ · ngôn ngữ, mở cùng máy, mèo · phiên bản + Thoát | |

Mọi câu, nhãn và cách viết số lấy từ HogCore (`MenuModel`, `MenuText`), đã theo `vi` / `en`.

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

## Tương phản

Chữ thường phải đạt **4,5 : 1**, icon và viền **3 : 1** (WCAG), ở cả hai giao diện và với **cả tám màu nhấn** macOS cho chọn. Màu nhấn gốc
không đạt: làm chữ trên khối sáng thì lục chỉ 1,9 : 1, vàng 1,2 : 1; làm nền cho chữ trắng cũng vậy. Nên `Theme` không dùng thẳng màu nhấn mà
**tính** ra màu gần nó nhất còn đọc được: pha dần với đen (giao diện tối: với trắng), mỗi bước 2 %, tới khi đạt 4,5 : 1 (`Theme.readable`,
`Theme.fill`). Tính lúc vẽ từ `NSColor.controlAccentColor`, nên màu Apple thêm sau này cũng đạt.

Nền để tính: khối ở giao diện sáng `#E4E4E4`, tối `#3A3A3C` (đều lấy gần màu chữ hơn nền thật một chút), và nền dòng "Của bạn" = nền khối
phủ 13 % màu nhấn. Số trong bảng là tỉ lệ tương phản; màu gốc lấy theo giá trị accent của macOS.

| Màu nhấn | Giao diện | Màu gốc | gốc trên khối | Chữ / icon (`accentInk`) | trên khối | trên nền "Của bạn" | Nền dưới chữ trắng (`accentFill`) | chữ trắng trên đó |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Xanh dương | sáng | `#007AFF` | 3,2 | `#0058B8` | 5,4 | 4,6 | `#0070EB` | 4,6 |
| Xanh dương | tối | `#0A84FF` | 3,1 | `#67B3FF` | 5,1 | 4,5 | `#0974E0` | 4,6 |
| Tím | sáng | `#953D96` | 4,9 | `#89388A` | 5,5 | 4,6 | `#953D96` | 6,2 |
| Tím | tối | `#A550A7` | 2,3 | `#CD9DCE` | 5,0 | 4,6 | `#A550A7` | 4,9 |
| Hồng | sáng | `#F74F9E` | 2,5 | `#9E3365` | 5,3 | 4,7 | `#CB4182` | 4,6 |
| Hồng | tối | `#F74F9E` | 3,5 | `#FA8EC1` | 5,3 | 4,6 | `#CB4182` | 4,6 |
| Đỏ | sáng | `#E0383E` | 3,4 | `#AA2B2F` | 5,3 | 4,5 | `#DC373D` | 4,5 |
| Đỏ | tối | `#FF5257` | 3,6 | `#FF9093` | 5,2 | 4,6 | `#D14347` | 4,6 |
| Cam | sáng | `#F7821B` | 2,0 | `#8F4B10` | 5,2 | 4,7 | `#B25E13` | 4,7 |
| Cam | tối | `#F7821B` | 4,4 | `#F9A052` | 5,5 | 4,6 | `#B25E13` | 4,7 |
| Vàng | sáng | `#FFC600` | 1,2 | `#7A5F00` | 4,8 | 4,6 | `#8F6F00` | 4,7 |
| Vàng | tối | `#FFC600` | 7,2 | `#FFC600` | 7,2 | 5,4 | `#8F6F00` | 4,7 |
| Lục | sáng | `#62BA46` | 1,9 | `#396C29` | 4,9 | 4,5 | `#458231` | 4,7 |
| Lục | tối | `#62BA46` | 4,7 | `#81C86B` | 5,6 | 4,6 | `#458231` | 4,7 |
| Xám | sáng | `#989898` | 2,3 | `#5E5E5E` | 5,1 | 4,6 | `#777777` | 4,5 |
| Xám | tối | `#8C8C8C` | 3,4 | `#B3B3B3` | 5,4 | 4,6 | `#767676` | 4,6 |

Màu mức (không theo màu nhấn), trên khối và trên nền nhãn của chính nó (màu hệ thống phủ 16 %):

| Mức | Sáng | trên khối · trên nền nhãn | Tối | trên khối · trên nền nhãn |
| --- | --- | --- | --- | --- |
| `ok` | `#176E31` | 5,0 · 4,5 | `#5FD27C` | 5,9 · 4,6 |
| `warn` | `#944A00` | 5,1 · 4,6 | `#FFB340` | 6,4 · 4,9 |
| `crit` | `#AC2319` | 5,5 · 4,5 | `#FF9087` | 5,2 · 4,6 |

Nút đỏ của hộp hỏi `#C4281C`: chữ trắng 5,7 : 1. Vòng ⏸ `#CC7700`: dấu trắng 3,4 : 1 (là icon, cần 3 : 1).

Chữ phụ là `Theme.quietText` (68 % màu chữ chính): 4,9 : 1 ở giao diện sáng, 5,0 : 1 ở tối. Không dùng `.secondary` cho chữ: của macOS chỉ 3,6 : 1 trên khối sáng, và lồng trong thứ đã phụ sẵn thì còn nhạt nữa.
`.tertiary` chỉ cho vạch, viền, mũi tên. Đặt màu ở chính câu chữ (`Rich`), không đặt ở khung chứa: nút và giá trị nằm trong khung sẽ nhạt theo.

Chưa nằm trong bảng: kính thật đổi màu theo hình nền phía sau, nên nền thật có thể tối hoặc sáng hơn nền để tính.

## Không giật

Số đổi mỗi giây; bố cục thì không.

- **Chiều cao dòng cố định** (`rowOne` / `rowTwo` / `rowSoft`). Chữ dài cắt `…`, không xuống dòng. Dòng phụ của câu trạng thái luôn chiếm một dòng.
- **Câu có số thì cao bằng chính nó lúc các số rộng nhất** (`Rich`, `Banner`, đo theo `MenuText.widest`): "0,9 GB" thành "12,3 GB" không làm câu rớt thêm một dòng.
- **Số nằm trong khung rộng cố định**, căn phải, `monospacedDigit`. Thanh đổi độ dài bằng hoạt hình 0,2 s, không đổi kích thước dòng.
- **Thứ tự "Đang chạy" đứng yên khi menu đang mở** (`UsageOrder`): xếp theo số đang có lúc mở menu, xếp lại **đúng một lần** khi lượt quét của lần mở đó về (Quét lại cũng
  vậy), và khi bấm đầu cột. Số trong dòng vẫn chạy.
- **Thứ tự queue đổi là sự kiện thật** (job vào, job lên đầu): hoạt hình theo id; nút của dòng vừa đổi khoá 1 giây (`QueueLocks`).
- **Có gì xê dịch thì cả khối khoá nút 1 giây** (`MenuLocks`, so `MenuLayout` của hai lần vẽ liền nhau): dòng thêm / bớt / đổi chỗ, khung lý do hay thẻ "Thiếu X" hiện / mất,
  phần đang mở dài ra. Chỉ số đổi thì không tính; người dùng tự mở một dòng cũng không.
- **Hộp hỏi nghỉ 0,6 giây đầu** (`Sheet`): nó hiện ngay dưới con trỏ, nên cú thứ hai của một lần nhấp đúp, hay cú bấm dành cho thứ vừa ở đó, không được thành câu trả lời. Hộp
  "Buộc tắt" nối tiếp là một hộp mới, cũng nghỉ như vậy; đang có hộp khác mở thì nó không chen vào.
- **Câu đầu menu** nói đúng lúc này: memory pressure lấy ở lượt nhìn queue (mỗi giây), không lấy của lượt quét; "Máy đang chạy job" chỉ khi có job đang chạy; ổ đĩa sắp đầy thì
  nói là cần dọn ổ. Job để lúc vắng máy không tính ở đâu cả: đầu khối ghi riêng "2 chờ · 1 chờ lúc vắng".
- **Khung lý do chung** đổi ý thì phải giữ được 3 giây mới hiện / mất (`SteadyReason`). Dòng "Chưa gán được" luôn vẽ, không có số thì "–".
- **Dòng đang mở nhớ theo id** (`openUsage`, `openClean`, `QueueBoard.opened`): lượt quét mới không đóng nó.
- **Lượt quét chưa về** (`MenuModel.usage == nil`): khối Đang chạy vẽ sẵn đủ số dòng dạng khung chờ; Queue không chờ lượt quét.
- **Toast và hộp hỏi vẽ đè**, không đẩy nội dung. Trang con cao bằng trang chính (`HogModel.mainHeight`).
- **Kiểm tự động:** `HogBar --steady <cảnh A> <cảnh B> [thứ đang mở…] [--lang vi|en]` dựng hai cảnh cùng dòng, khác mọi con số, đo khung từng dòng (`View.track`): lệch phải bằng 0.

## VoiceOver

Mỗi dòng đọc thành một câu trọn ý (`MenuText.spoken`): "Jest · web-app, của bạn, đứng thứ 2, cần 1,5 GB, chờ 3 phút, thiếu 0,6 GB." Không đọc giây: câu đổi mỗi giây thì không bao giờ đọc hết. Dòng mở được
thì kèm "đang mở" / "đang đóng". Nút đọc là chữ trên nút rồi tới thứ nó tác động ("Chạy trước: Jest · web-app"), kèm gợi ý bấm thì được gì (chính là tooltip). Nút chỉ có hình luôn có cả tooltip lẫn nhãn.

## Luật dùng

- Menu không cao hơn màn hình: `CappedColumn` cho phần giữa cuộn khi không đủ chỗ; đầu trang, thanh nhảy và chân trang ghim lại.
- Menu đóng: **con mèo chạy** (mục trên); hog chỉ đọc queue, RAM, CPU, nhiệt mỗi 2 s. Mở menu: hiện lần quét gần nhất ngay, quét lại nền (vòng quay
  nhỏ ở chân, có chỗ riêng nên giờ cập nhật không xê dịch); queue đọc mỗi giây.
- **Nút cuối dòng job** (`MenuQueue.Slot`, HogCore quyết): job của bạn đứng đầu mà chỉ thiếu RAM thì không có nút, thẻ "Thiếu X" bày sẵn; "Chạy ngay"
  chỉ ở job đứng đầu của phiên tự chạy; các job sau có "Chạy trước"; job đang nghỉ có "Chạy tiếp". Nút làm mất việc ("Dừng…") nằm trong phần mở ra.
- **"Dọn" nghỉ từ lúc mở menu tới 1 giây sau khi lượt quét mới về** (mọi lượt quét, kể cả Quét lại): bằng chứng "0 client" đang hiện là của lượt trước. Đầu khối ghi
  "Đang quét máy…" trong lúc đó.
- **Bấm Dọn hay Dừng thì hog nhìn lại máy trước khi làm** (`Stopper.renew`, khoảng 1–2 giây, nút hiện "Đang dọn…"): lý do không còn, hoặc có điều mới phải hỏi, thì không dừng gì và `ToastBar` nói vậy.
- Danh sách tự đổi mỗi giây, kể cả đúng lúc người dùng bấm: trạng thái hoặc thứ tự của dòng vừa đổi thì mọi nút của dòng khoá 1 giây.
- **"Dọn"**: thứ danh mục ghi `losesNothing` thì một chạm; thứ khác hỏi lại bằng `AskCard`. Cả hai đều qua đủ cổng an toàn của `Stopper`; cổng nào
  không qua, hoặc cần một tiếng "có", thì mở `StopSheet` kèm lý do. Dòng gộp nhiều thứ nhỏ là bấy nhiêu plan (`CleanPlans`): cái nào qua cổng thì dọn, cái bị giữ thì hỏi riêng. Đóng menu là bỏ hộp đang mở. Buộc tắt (SIGKILL) luôn là một hộp riêng.
- **Thứ "chưa chắc"** (có dấu hiệu không ai dùng mà hog không dám kết luận) nằm cuối "Nên dọn", không có nút dọn, không tính vào số ở đầu khối. Mở dòng ra thì nói hog thấy gì, và nút "Xem process" dẫn tới trang của nó:
  ai chắc là không cần thì dừng ở đó, sau một hộp hỏi nói rõ là hog chưa chắc.
- **Đầu khối "Nên dọn" có hai số tách nhau**: "giữ 1,7 GB" là thứ hog dọn được, đúng bằng số ở dòng đầu menu; "922 MB bạn tự đóng" là Claude session để không, hog không đóng thay nên dòng đầu không nhắc tới. Không đo được thì không ghi số.
- Tắt Queue lúc còn job chờ hoặc đang nghỉ cũng hỏi lại, nói rõ mấy job sẽ chạy ngay.
- "Đang chạy" ở trang chính: 5 dòng đầu theo cột đang xếp, rồi hai dòng hệ thống, rồi "Tất cả N process" kèm tổng phần không hiện. Thứ từ 500 MB hoặc 5 % CPU trở lên có dòng riêng dù nó thuộc "Khác": "Khác" luôn đứng cuối.
  Đã có dòng riêng thì giữ tới khi xuống dưới 60 % mức đó, để không hiện rồi mất theo từng lượt quét. Mở một dòng ra thì thấy 6 thứ đầu **theo cột đang xếp**, cộng mọi thứ từ 500 MB hoặc 5 % CPU, và một dòng gộp
  phần còn lại; đủ từng process ở trang Tất cả. Hai thứ nên dọn cùng loại là một dòng ("TypeScript server ×2"): không đủ chỗ cho tên dự án, mà hai dòng giống hệt nhau thì không ai phân biệt được.
- "Thiếu X" là số phải có thêm thì job mới vào được, kể cả khi phép trừ ra số âm (`MenuRoom.shortGb`). Phép trừ viết đủ các số, kể cả khi ra số âm ("= −1,9 GB, chưa còn chỗ"), để cộng lại được. Dọn một thứ là đủ thì
  dòng đầu menu nói đúng điều đó, dù job là của ai và dù cuối dòng của nó là nút hay thẻ (`Job.shortOf`). Hết hạn mức job nặng thì nói "chờ lượt", không nói "chờ RAM": dọn không giúp gì.
- **Đang giữ khác với trả lại.** Con số ở mỗi dòng là footprint: thứ đó **giữ** bao nhiêu, kể cả phần đã nén hoặc ở swap. Dọn nó thì "RAM khả dụng" chỉ thêm phần nó chiếm trong bộ nén của macOS
  (`MenuCleanup.gain`: phần không còn nằm trong RAM × tỉ lệ chiếm / chứa của bộ nén, thường khoảng 0,45); phần còn nằm trong RAM thì macOS vốn đã tính là khả dụng. Đo 25/12: tắt một process 0,9 GB còn trọn trong RAM,
  mức khả dụng không đổi. Nên "là đủ" / "chưa đủ" xét theo số trả lại, làm tròn xuống, và không đo được thì không hứa gì; phần mở ra của dòng nói cả hai số.
  Một thứ chỉ có **một** số "thêm được" (`MenuCleanup.gainGb`, xuống tới 0,1 GB): thẻ "Thiếu", phần mở ra và câu báo sau khi dọn ("trả lại chừng 0,3 GB") đều nói đúng số đó. Số "giữ" của orphan tính cả thứ nó đã mở, và số thêm được cũng vậy; thứ khác, kể cả Claude session, thì cả hai chỉ tính chính nó (session nằm dưới session khác có dòng riêng, không được đếm hai lần).
- **Trang của một process tìm lại dòng của nó theo chính process đó** (PID + giờ bắt đầu, `MenuUsage.line`), không theo id của dòng: đang đọc mà có thứ nối vào nó, hoặc nó sang "Nên dọn", thì id đổi.
- Dòng của "Nên dọn": tên là **thứ gì**, dòng dưới bắt đầu bằng **dự án** ("design-kit · chạy 15 giờ") vì đó là chỗ phân biệt hai thứ cùng tên. Tên phải đọc được trọn: nhãn ("orphan") mà làm nó bị cắt thì nhãn xuống đứng đầu dòng dưới.
- CPU ở mọi dòng là **% của cả máy** (cộng lại ra ô CPU), không phải % một nhân như Activity Monitor. RAM là footprint.
- Đọc và ghi queue đều ngoài luồng chính, không liệt kê process (macOS có lúc treo việc đó cả phút khi máy nghẽn).
- Bấm nút xong, chỗ của nút hiện "Đang dừng…" / "Đang đưa lên…" cùng kích thước. Không gửi được, hoặc 15 s sau job vẫn chưa làm theo: báo ở `ToastBar`.
- Thông báo của macOS khi hog tự cho nghỉ, dừng hẳn, hoặc chặn một job (người bấm dừng thì không báo lại); bấm vào thì mở menu (`QueueNotifier`, luật ở `QueueDigest`).
- **Lượt quét treo** (macOS giữ một câu hỏi về process lúc máy nghẹt): sau 30 giây "Quét lại" bấm được, lượt mới chạy và kết quả lượt cũ bị bỏ (`ScanTurns`). Tối đa ba lượt chưa về cùng lúc. Đầu khối Nên dọn
  ghi "macOS chưa trả lời"; "Dọn" vẫn nghỉ vì chưa có bằng chứng mới.
- **"Bỏ khỏi queue" không bao giờ dừng job đang chạy**: job vừa kịp vào chạy thì nó chạy tiếp, `ToastBar` báo một câu.
- "Chưa đo được" (Docker tắt, VS Code không trả lời…) nằm trong Cài đặt.
- Ảnh `HogBar --render` (off-screen) **không vẽ được kính**: bộ ghép hình của macOS vẽ nó. Khi render, `Theme.offscreen` thay kính bằng
  nền phẳng và nút kính bằng nút viền, nên ảnh trong [menu/](menu/) chỉ để xem **bố cục**; chất liệu thật xem trên app.
  `HogBar --render <thư mục>` vẽ sáu cảnh mẫu của HogCore (`MenuModel.sample`), sáng và tối; `--scenes` vẽ cảnh từ file JSON.
