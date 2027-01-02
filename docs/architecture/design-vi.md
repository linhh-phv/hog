# hog — thiết kế giai đoạn 1

> Trạng thái: **đã duyệt** (2026-10-26), cả 10 câu ở mục 12 đã chốt. **Giai đoạn 1 đã triển khai** (lõi, CLI, app thanh menu, skill trong hub).
> Chỗ thực tế khác thiết kế được sửa thẳng vào tài liệu và ghi ở mục 13 (user: *"sau khi triển khai xong thì có gì update sau"*).
> Đổi so với bản 1 (2026-10-15): viết bằng **Swift** thay vì Go, có **app trên thanh menu macOS** ngay giai đoạn 1, và
> thêm **tầng giải nghĩa số đo** (mục 5) — cả ba do chủ dự án chốt ngày 2026-10-26.
> Ngôn ngữ: tiếng Việt, vì người duyệt là chủ dự án; README và code của repo vẫn là tiếng Anh.
> Số đo trong tài liệu là **đo trên một máy macOS 16 GB** ngày 2026-10-15 hoặc 2026-10-26; chỗ chưa kiểm được ghi rõ.

## 1. Bài toán và phạm vi

Máy dev 16 GB bị chậm, mà thứ chiếm RAM thật thường **không mở cổng TCP nào** nên `lps` v0.1.0 (chỉ liệt kê
cổng LISTEN) không thấy: language server của VS Code, `watchman` không còn ai dùng, các phiên Claude bị bỏ quên, container
chết đi sống lại sau OrbStack. Muốn biết phải gõ tay hơn chục lệnh `ps`/`top`/`lsof` và đọc log. Còn mở Activity
Monitor thì thấy rất nhiều cột số (Memory, Real Mem, Compressed, Cached Files, Wired, Swap…) mà **không biết số nào
nói lên điều gì, nên không dựa vào đó để quyết định tắt cái nào được**.

`hog` trả lời bốn câu hỏi, theo thứ tự:

1. **Máy có đang thiếu tài nguyên không?** — một câu trả lời bằng lời, dựa trên áp lực bộ nhớ, RAM nén, swap, CPU.
2. **Cái gì đang ăn, và nó thuộc về ai?** — gom theo app, cửa sổ VS Code, dự án, phiên Claude, thay vì 600 tiến trình rời.
3. **Có nên tắt không, tắt thì mất gì?** — hog **đề xuất kèm bằng chứng**, người quyết định.
4. **Mỗi con số nghĩa là gì?** — mọi số hiển thị đều có giải nghĩa bằng lời thường, kèm tên tương ứng trong Activity Monitor.

Ngoài phạm vi giai đoạn 1: nút "Hỏi Claude" và "Lưu vào danh mục" trong app (giai đoạn 2), lịch sử RAM và thông báo
(giai đoạn 3), Linux/Windows, tự động dừng không có người xác nhận, bất kỳ lời gọi mạng nào của chính hog.

## 2. Kiến trúc

```text
                    ┌──────────────── HogCore (thư viện Swift) ────────────────┐
 máy ──► Tầng 1 Cảm biến (tất định) ──► snapshot
                    Tầng 2 Quy tắc + danh mục (dữ liệu) ──► findings (kết luận có bằng chứng)
                    Tầng giải nghĩa (dữ liệu) ──► câu trả lời một dòng + nghĩa của từng số
                    Hành động dừng + cổng an toàn (mục 8)
                    └──────────────────────────────────────────────────────────┘
          hai mặt dùng chung HogCore:   `hog` (CLI, `--json` cho Claude/hub)   ·   HogBar (app thanh menu)
 Tầng 3  Claude (ngoài hog): đọc `hog --json`, giải thích thứ lạ, ghi giải thích tốt vào danh mục
```

CLI và app **không có logic riêng**: mọi đo đạc, kết luận, giải nghĩa và cổng an toàn nằm ở `HogCore`, nên bấm "Tắt"
trong app và gõ `hog stop` đi qua đúng một đường.

Nguyên tắc xuyên suốt:

- **Đo, không suy.** Mỗi kết luận dẫn về các con số đo được; thứ chưa đo được mang giá trị `null`, không bao giờ
  được coi là "không có".
- **Nói bằng lời trước, số sau.** Người xem đọc câu kết luận trước; con số là bằng chứng, và con số nào cũng giải
  nghĩa được (mục 5).
- **Khôn dần bằng dữ liệu.** Gặp thứ lạ thì thêm một file vào danh mục, quy tắc hoặc bảng giải nghĩa — không thêm `case` vào code.
- **Chỉ đọc cho tới khi người xác nhận.** Cảm biến không được khởi động, đánh thức hay thay đổi bất cứ thứ gì (mục 3.2).
  Ngoại lệ từ 2026-12-24: lệnh được **giao** cho hog, bằng `hog run` hoặc qua cửa của phiên Claude (`hog gate`), thì hog tự
  quyết chạy, chờ, tạm dừng, dừng ([thiết kế hàng chờ](run-queue-vi.md)). Mọi thứ khác giữ nguyên nguyên tắc này.
- **Claude không có đường tắt.** Claude đọc snapshot, đề xuất, còn việc dừng đi qua đúng các cổng an toàn như người.
- **hog không được là thứ ăn RAM.** App thường trú phải nhẹ và tự hiển thị nó đang dùng bao nhiêu (mục 9.2).

## 3. Tầng 1 — Cảm biến

### 3.1 Nguồn dữ kiện

Ưu tiên **API native của macOS** (nhanh, không phải phân tích văn bản); chỉ gọi lệnh ngoài cho thứ không có API
(`code --status`, `watchman`, `lsof`). ✔ = đã chạy thử được bằng Swift trên máy; ○ = chưa thử.

| Dữ kiện | Nguồn | Thời gian | | Điều đã kiểm / bẫy |
| --- | --- | --- | --- | --- |
| Danh sách tiến trình | `proc_listallpids` | — | ✔ | 587 tiến trình (2026-10-26). |
| RAM thật của tiến trình | `proc_pid_rusage` → `ri_phys_footprint` | **1 ms cho 587 tiến trình** | ✔ | **Khớp cột MEM của `top`**: watchman 1316M/1316M, Discord 499M/499M. `top` mất 1,85 s cho cùng việc. Tiến trình của root (WindowServer, launchd…) trả lỗi quyền (EPERM) → 387/587 đọc được; phần còn lại xem mục 3.5. |
| Phần còn nằm trong RAM | `ri_resident_size` | (cùng lời gọi) | ✔ | Tỉ lệ `resident / footprint` cho biết tiến trình **có đang được đụng tới không**: watchman 6M/1316M (gần như toàn bộ đã bị nén hoặc đẩy ra swap), phiên Claude đang chạy 191M/225M. Tỉ lệ có thể > 1 vì resident tính cả bộ nhớ dùng chung → kẹp về 1. |
| Phần bị nén của từng tiến trình | **không có API native** cho tiến trình khác | — | ✔ (đã thử) | `footprint − resident` **không** thay được: đúng với watchman (1310 so với `top` 1313) nhưng sai với phiên Claude (34 so với 134). Nên `compressed_bytes` của tiến trình là `null` ở lần quét nhanh; khi người xem mở chi tiết một thứ, gọi `top -l 2 -s 1 -stats pid,cmprs -pid <pid>` (≈ 1,85 s) để lấy số thật. |
| Cha–con, uid, giờ khởi chạy | `proc_pidinfo(PROC_PIDTBSDINFO)` → `pbi_ppid`, `pbi_uid`, `pbi_start_tvsec`; **dự phòng** `sysctl KERN_PROC_PID` (`kinfo_proc`) | < 1 ms | ✔ | Giờ khởi chạy là phần **danh tính** của tiến trình (mục 8, G3). **Giới hạn (qa đo):** `PROC_PIDTBSDINFO` trả EPERM cho tiến trình không phải của user (200/563, cả khi chạy từ job launchd — là hành vi của macOS, không phải sandbox), làm đứt chuỗi tổ tiên ở tiến trình root như `login` dưới Terminal.app (ảnh hưởng G1) và cho `own` = `null`. `kinfo_proc` đọc được 535/536, gồm cả các PID đó → dùng làm dự phòng; vẫn không đọc được thì chuỗi tổ tiên dừng ở đó và **G1 coi phần còn thiếu là tổ tiên có thể của hog** (chặn, không cho qua). |
| Đường dẫn thực thi | `proc_pidpath`, dự phòng `KERN_PROCARGS2` | < 1 ms | ✔ | Tên đầy đủ, không bị cắt 16 ký tự như `top`. **Bẫy (qa đo):** file thực thi đã bị xoá/thay (app được cập nhật trong lúc tiến trình cũ còn chạy) thì `proc_pidpath` trả rỗng (errno 2), còn `KERN_PROCARGS2` vẫn có đường dẫn lúc khởi chạy — nhưng đó là đường dẫn **đúng như truyền vào `execve`**, chưa resolve (reviewer thử: chạy `./mysleep` thì ra `./mysleep`), nên chỉ nhận khi là **đường dẫn tuyệt đối**. Không có đường dẫn tuyệt đối nào → `exe_path` = `null`, kéo theo `orphan` = `null`. |
| Tham số dòng lệnh | `sysctl KERN_PROCARGS2` | — | ✔ (qa) | Cần để nhận diện (vd `--resume`, `typesMap.json`). Dự phòng: `ps -o command=` (0,06 s, đã kiểm). |
| cwd | `proc_pidinfo(PROC_PIDVNODEPATHINFO)` | < 1 ms | ✔ | Thay cho gọi `lsof -d cwd` từng tiến trình như `lps` v0.1.0. |
| CPU của tiến trình | `ri_user_time + ri_system_time`, hai mẫu cách nhau | — | ✔ | Đổi đơn vị bằng `mach_timebase_info`. CLI lấy hai mẫu cách 1 s. App lấy mẫu thứ nhất lúc mở menu và mẫu thứ hai lúc quét đầy đủ xong (~2 s) — **không** dùng mẫu của lần mở menu trước (có thể cách hàng giờ, ra trung bình nhiều giờ). CPU trung bình cả đời = tổng thời gian CPU / tuổi. |
| CPU của chương trình đã xong (2026-12-25) | `ri_child_user_time + ri_child_system_time` của tiến trình cha, cùng hai mẫu đó | — | ✔ | Một lượt build là hàng trăm chương trình sống chưa tới một giây, không mẫu nào thấy: chỉ cộng những tiến trình có mặt ở cả hai mẫu thì gần nửa sức máy bị tính cho macOS. Nhân cộng giờ CPU của con vào cha lúc cha nhận kết quả, nên phần đó về đúng dự án. Con đã được thấy ở mẫu đầu thì trừ phần đã đếm đi (`CPUAccounting`): không trừ thì một lệnh chạy hai phút trả về một cục. Tiến trình mở giữa hai mẫu tính trọn. |
| CPU của chương trình hệ thống (2026-12-25) | `/bin/ps -axo pid=,ppid=,uid=,time=,comm=`, ngay trước và ngay sau khoảng đo CPU | ~50 ms mỗi lần | ✔ | macOS chạy chương trình của nó bằng user khác, hog không được đọc (`EPERM`), còn `/bin/ps` thì có quyền root nên đọc được. Chỉ lấy tiến trình của user khác, trừ chính lệnh `ps` đó. Nhân (`kernel_task`) thì cả `ps` cũng không thấy: phần đó nằm trong `cpu.rest_pct`. Hạn 1,5 giây: lúc máy ảo mở app, macOS có khi giữ câu hỏi về mọi tiến trình cả phút, khi đó cả phần này là `null`. |
| Áp lực bộ nhớ | `sysctlbyname("kern.memorystatus_vm_pressure_level")` | < 1 ms | ✔ | 1 = bình thường, 2 = cảnh báo, 4 = nghiêm trọng (theo tài liệu XNU; trên máy mới thấy giá trị 1). Đây là chỉ báo chính thức; **không** dùng "free %" của `memory_pressure`. |
| Nhiệt độ CPU/GPU, quạt (2026-10-27) | SMC (`AppleSMC`) qua `IOConnectCallStructMethod` selector 2, cấu trúc 80 byte; chỉ hai lệnh **đọc**: lấy thông tin khoá (9) và đọc khoá (5) — không bao giờ ghi (6). Chip: `sysctl machdep.cpu.brand_string`. Khoá nhiệt theo đời chip là **dữ liệu** `Resources/smc/<id>.json` (ghi đè ở `~/.config/hog/smc.d/`); khoá quạt `FNum`, `F<n>Ac/Mn/Mx` chung mọi đời Apple Silicon nên ở trong code | ~3 ms | ✔ | Không cần root (M1 Pro, macOS 27). Khoá **Apple không công bố**: M1 Pro có `Tp00…Tp0c` theo bộ ba (10 bộ = 10 nhân), bảng `m1-pro` (chỉ chip này, `verified: true`) lấy khoá giữa mỗi bộ; M1/M1 Max/M1 Ultra cùng khoá theo Stats ở bảng `m1`, `verified: false` — ép tải 15 s thì 50–53 → 67–77 °C, GPU `Tg05/0D` 51 → 61 °C (khoá phản ứng với tải thật). M2/M3/M4 lấy từ app mã nguồn mở Stats (MIT, `Modules/Sensors/values.swift`, commit `ee4265f`), `verified: false`. Cảm biến HID (`IOHIDEventSystemClient`, API riêng) trên máy này chỉ cho `PMU tdie/tdev` (~38 °C, chip quản lý nguồn), không có tên cụm nhân → không dùng. Giá trị ngoài 1–150 °C bị bỏ; chip không có bảng → `null`, không đoán. **Bẫy:** cấu trúc C có đệm (`keyInfo` ở byte 28, `bytes` ở 48) mà tuple Swift thì không → dựng mảng 80 byte bằng tay; `.map(Double.init)` trên `UInt64` chọn nhầm `Double(bitPattern:)` (`FNum` 2 thành 1e-323). |
| Swap | `sysctlbyname("vm.swapusage")` | < 1 ms | ✔ | `total` thay đổi theo thời điểm (5120M ngày 15, 4096M ngày 26). |
| RAM toàn máy, RAM nén | `host_statistics64(HOST_VM_INFO64)` | < 1 ms | ✔ | Chạy được, khớp `vm_stat` (qa đo: occupied 5,25 GiB, stored 10,75 GiB). Phép thử đầu tiên của Claude trả toàn số 0 là do lỗi trong phép thử, không phải do API. "Pages occupied by compressor" (RAM vật lý bộ nén chiếm, khớp `top`) và "Pages stored in compressor" (dữ liệu logic đã nén) là **hai con số khác nhau**, gấp nhau ~2 lần (ngày 26: 5,4 GB và 10,6 GB) — hog xuất cả hai, tên khác nhau. |
| Job của launchd | `launchctl list` (PID ↔ label); `launchctl print gui/<uid>/<label>`, không thấy thì `user/<uid>/<label>` (qa: 28/155 job đang chạy chỉ có ở domain `user/`) — đọc **cấu hình đang nạp**, không đọc plist trên đĩa | 0,03 s mỗi lệnh | ✔ | Ngày 26: 290 tiến trình của user có cha là PID 1, **172** trong số đó là job launchd có label. watchman là job `com.github.facebook.watchman` với LaunchAgent do **chính watchman tạo** khi tự khởi động: `RunAtLoad = true`, `KeepAlive = { Crashed = true }` — launchd **chỉ** bật lại khi nó crash (`man launchd.plist`, mục Crashed), **không** bật lại khi tắt bình thường. Widget (`.appex`) có cha là PID 1 nhưng **không** có trong `launchctl list`. Fact `launchd.restarts_after_stop` lấy từ **`launchctl print`**, không từ plist: qa thử ghi đè plist mà không reload thì job vẫn chạy theo cấu hình cũ, đọc plist sẽ ra sai; và job không có plist (`launchctl submit`) vẫn có thể được giữ sống. Ánh xạ (qa thử từng dạng bằng job riêng): dòng `properties` có `keepalive` (`KeepAlive = true`, kể cả job submit không plist) → `true`; `semaphores` chỉ có `after crash => 1` (`Crashed = true`, như watchman) → `false`; `after crash => 0` (`Crashed = false`: bật lại khi thoát **bình thường**, tức đúng lúc hog dừng nó) → `true`; `successful exit => 0` (`SuccessfulExit = false`: SIGTERM bị bật lại) → `true`; semaphore khác (`PathState`… chưa thử) → `null`. Không có `keepalive` lẫn semaphore (7 job `application.*` do runningboardd submit; job không có `KeepAlive`) → `false`. **Không phải job** (`launchd.label` = null) → `false`. Job có label mà `print` lỗi ở cả hai domain → `null`. **Đã thử (qa, job launchd riêng cùng cấu hình `KeepAlive = { Crashed = true }`):** SIGTERM và SIGKILL không bị bật lại (theo dõi 18–24 s), SIGSEGV bị bật lại sau ~9 s. Log của watchman thật: sau một lần SIGTERM nó nằm yên 17 phút tới khi có client gọi; sau `shutdown-server` ngày 15 nằm yên 21 phút. |
| Cổng LISTEN, số kết nối | `lsof -nP -iTCP -sTCP:LISTEN` và `…:ESTABLISHED` | < 0,2 s | ✔ | Cách `lps` đang dùng. Bản native (`proc_pidfdinfo` cho socket) để sau. |
| Cửa sổ VS Code | `code --status` | 2,7–2,8 s (ngày 15 đo được 1,73 s) | ✔ | Cho `window [N] (tiêu đề)`, `extension-host [N]`, `file-watcher [N]` cùng số `N` và PID. **Cột `Mem MB` của lệnh này in số rác** (hàng chục tỷ MB) → không dùng. Cây cha–con đã đủ quy một tiến trình về `extension-host [N]`; `code --status` chỉ cần để biết `N` ↔ tiêu đề cửa sổ. |
| Phiên Claude | `~/.claude/sessions/<pid>.json` | < 0,01 s | ✔ | Có `pid`, `sessionId`, `cwd`, `startedAt`, `procStart`, `kind`, `entrypoint`, `status` (`idle`/`busy`), `statusUpdatedAt`. `procStart` là chuỗi kiểu `ps lstart` nhưng ở **giờ UTC** (`"Mon Oct 26 03:31:30 2026"`), độ phân giải giây — qa đo trên máy +07: so với `ps lstart` lệch đúng 25200 s ở 11/11 phiên, so với `pbi_start_tvsec` (coi chuỗi là UTC) lệch 0 s ở 11/11. Ngày 15: 7 phiên `idle` từ 178 đến 331 phút, 1 phiên `busy` cách 3 phút. Là định dạng nội bộ của Claude Code, **không có cam kết ổn định** → đọc dung sai (mục 3.3). Không đọc `*.key` cùng thư mục. |
| Lần hoạt động cuối (dự phòng) | mtime của `~/.claude/projects/<thư-mục>/<sessionId>.jsonl` | < 0,01 s | ✔ | Chỉ dùng khi thiếu `sessions/<pid>.json`. **Không giải mã tên thư mục** (`/` và `-` đều thành `-`, mơ hồ). |
| watchman | `watchman --no-spawn --no-local watch-list`, `… debug-get-subscriptions <root>`, `… get-pid` | 0,19 s | ✔ | Theo `watchman --help`, mặc định nó **thử khởi động service nếu chưa có** → luôn có `--no-spawn --no-local` (qa đã thử với socket không tồn tại: rc=1, không in gì, không sinh tiến trình, không tạo LaunchAgent → quy ước **rc=1 + rỗng = `unavailable`**). `subscriptions: []` = không client nào đăng ký; trigger không nằm ở đó mà ở `subscribers` (đo 2026-12-25), nên đếm cả hai. Có thể có hai server cùng chạy, lệnh chỉ nói chuyện với một: số đo chỉ tính cho đúng process có PID mà `get-pid` trả lời, bản kia là `null`. Ngày 26: server chạy từ ngày 15 (cha là PID 1, cwd `/` — là daemon nên **không** khớp định nghĩa "mồ côi" ở mục 3.4), footprint 1316M, resident 6M. |
| Docker / OrbStack | Docker Engine API qua unix socket (không gọi CLI `docker`) | — | ○ | OrbStack đang chạy nhưng engine tắt thì `~/.orbstack/run/docker.sock` **không tồn tại** (đã kiểm) → `unavailable`, không phải lỗi, không bao giờ đánh thức engine. Lấy `State.Status`, `State.StartedAt`, `RestartCount`, `HostConfig.RestartPolicy`, cổng publish. `RestartCount` **cộng dồn từ lúc tạo** → phải xét cùng trạng thái/thời gian chạy. Docker API **không cho số kết nối**: `container.connections` = kết nối ESTABLISHED tới cổng publish (từ `lsof`); không publish cổng → `null`, không phải 0. |

**Thời gian (qa đo lại ngày 26):** `code --status` 2,7–2,8 s ở cả load 2 lẫn load 8–20 (lần đo đầu ngày 15 ra 1,73 s — nguyên nhân lệch chưa rõ, không phải do tải);
`watchman debug-get-subscriptions` ~0,17 s **mỗi root** (12 root ≈ 2 s). Quét tuần tự mất 5,0–6,0 s, **song song 2,75–3,33 s**; đường `--fast` 0,04–0,05 s. Do đó:
- Các cảm biến **chạy song song**; câu hỏi watchman cho từng root cũng chạy song song, tối đa 64 root. **Quá trần thì `watchman.subscriptions` = `null`** (không phải 0 trên số root đã hỏi), nên `watchman-no-subscribers`
  không kích hoạt — log watchman thật từng có 63 root (ngày 15) và 348 root (ngày 26); hỏi một phần rồi kết luận "không ai dùng" là suy.
  12 root song song mất 0,35 s (qa).
- Mục tiêu: `hog` < **4 s**; `hog --fast` (bỏ `code --status`, watchman **và mẫu CPU thứ hai** — `cpu.now_pct` = `null`, chỉ còn CPU trung bình cả đời) < **0,5 s**; lần quét nhẹ của app
  (API native) < 0,1 s.

### 3.1b Tìm lệnh ngoài khi chạy dưới dạng app

App mở từ Finder hay khi đăng nhập **không thừa hưởng `PATH` của shell** (trên máy: `launchctl getenv PATH` rỗng), mà `code` nằm
ở `~/.local/bin` và `watchman` ở `/opt/homebrew/bin`. Nên `HogCore` **không gọi lệnh theo tên trần**: mỗi lệnh ngoài có danh sách
đường dẫn tuyệt đối để dò (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, shim `code` bên trong
`Visual Studio Code.app/Contents/Resources/app/bin/`), ghi đè được trong `~/.config/hog/config.json`; không tìm thấy → cảm biến
`unavailable` với ghi chú "không tìm thấy lệnh X", không phải "không có X". **Chưa kiểm bằng app thật** — kiểm ngay ở bản chạy đầu tiên.

### 3.2 Bẫy "tự khởi động" — quy tắc cứng cho mọi cảm biến

Một lệnh chỉ-đọc mà vô tình **bật** một dịch vụ là lỗi nặng hơn không đo. Do đó:

(Ngoại lệ duy nhất cho "chỉ đọc", thêm sau qa 2026-10-26: `code --status` hết giờ thì hog dọn đúng tiến trình `Code --status` và file
`code-stdout-*` mà chính lần gọi đó để lại, rồi ghi bộ ngắt — xem mục 13.)


- Trước khi nói chuyện với một dịch vụ: kiểm sự tồn tại (socket, tiến trình). Không có → `unavailable`.
- Cờ chống tự khởi động bắt buộc (`watchman --no-spawn --no-local`). Cảm biến nào chưa chứng minh được là không
  khởi động gì thì **không được thêm**.
- Gọi `code --status` chỉ khi đã thấy tiến trình chính của VS Code, và có timeout (5 s).
- Mọi lệnh con có timeout; hết giờ → cảm biến `error`, phần còn lại vẫn hiển thị.

### 3.3 Độ bền khi nguồn thay đổi

Mỗi cảm biến trả `status` ∈ {`ok`, `unavailable`, `skipped`, `error`} kèm `took_ms` và `note` (trong `sensors[]` của
snapshot). Trường không lấy được là `null`. Đọc JSON của Claude Code bỏ qua khoá lạ, thiếu khoá → `null`; **định dạng
đổi thì phần "phiên Claude" tụt về `unavailable` kèm ghi chú**, phần còn lại vẫn chạy.

### 3.4 Quy chiếu "ai sở hữu"

Một tiến trình có thể có nhiều thuộc tính sở hữu: `app`, `window`, `project`, `session`. Theo thứ tự:

1. Đi ngược chuỗi cha tới `launchd` (PID 1), ghi mọi tổ tiên.
2. **Phiên Claude**: PID khớp một `sessions/<pid>.json` **và** `procStart` trong file (đọc như **UTC**) khớp `pbi_start_tvsec` của tiến trình, sai lệch ≤ 1 s (chống file cũ /
   PID tái sử dụng; thiếu `procStart` thì so `startedAt` với dung sai 5 s) → `session = claude:<pid>`, `project` từ `cwd`.
3. **Cửa sổ VS Code**: tổ tiên là `extension-host [N]` (hoặc `window [N]`) → `window = vscode:N`, nhãn là tiêu đề cửa sổ.
4. **App**: đường dẫn thực thi nằm trong `<tên>.app` → `app = <tên>`.
5. **Dự án**: từ cwd đi lên tìm `.git`, `package.json#name`, `go.mod`, `Package.swift`…, hoặc từ tiêu đề cửa sổ.
6. **Mồ côi** (`orphan: true`) khi **đủ cả**: cha là PID 1; **không** phải job của launchd (`launchctl list`); file thực thi **không**
   nằm trong `.appex`/`.xpc` (widget, dịch vụ XPC); **không** dưới `/System`; cwd trong thư mục người dùng **hoặc ở chỗ tạm**.
   Riêng mục họ `language-server` và `editor` của danh mục thì cwd `/` cũng tính: VS Code mở từ Dock làm việc ở `/`, và mọi thứ nó bật cũng vậy (đo 2026-12-25: extension host và cả ba process TypeScript), nên trước đó hog chưa bao giờ thấy đúng thứ mà `orphan-quiet` sinh ra để tìm.
   Chỗ tạm (2027-01-02) là `/tmp`, `/var/tmp` và `$TMPDIR` (`/var/folders/…/…/T`; `C` và `X` bên cạnh là bộ đệm của macOS và app, không tính). Ở đó app cũng tự làm việc của nó, nên một **phần của app
   đang mở** (file thực thi trong `X.app`, không phải chương trình chính, và chương trình chính của `X` đang chạy) thì không phải mồ côi. Ngoại lệ: helper của editor (danh mục biết chúng), và công cụ dòng lệnh trong `Xcode.app/Contents/Developer`, vì shell nào cũng gọi
   được chúng dù Xcode mở hay không.
   - File thực thi nằm trong một app **không** phải lý do để loại. Ca 2027-01-01: một bài thử Swift treo 16 giờ với 113 % một nhân, bị ghi là của Xcode và `orphan: false`. Nguyên nhân là cwd `/private/tmp/…` nằm ngoài
     thư mục người dùng, không phải vì nó ở trong `Xcode.app`: cùng file đó chạy trong một dự án ở thư mục người dùng thì vốn đã là mồ côi.
   - Vì sao không giữ định nghĩa của `lps` (cha PID 1 + cwd trong thư mục người dùng): qa đo ngày 26 có 108 tiến trình như vậy,
     toàn widget/extension của macOS — bị coi nhầm là mồ côi.
   - **Đã thử định nghĩa mới** trên máy (hai lần, Claude và qa): bắt đúng python3 và node server mồ côi do test tạo; loại đúng job
     launchd có cwd trong home và tiến trình có cwd `/`. Lần đo của qa có **2 bắt nhầm** — widget Word/Excel mà file thực thi đã bị
     thay khi app cập nhật, `proc_pidpath` trả rỗng nên lọt bộ lọc `.appex`; dùng `KERN_PROCARGS2` thì 0 bắt nhầm (đã sửa ở mục 3.1).
   - **Giới hạn đã biết:** daemon mà người dùng **cố ý** tách khỏi shell (tmux, screen, Gradle daemon) khớp định nghĩa mồ côi. Chúng
     được loại bằng danh mục: mục danh mục có `"detached_by_design": true`, và fact `catalog.detached` = true. Fact này là `false` khi không
     khớp mục nào (khớp danh mục là phép tất định, không phải thiếu số đo); daemon lạ chưa có trong danh mục thì chỉ được **hiện** là
     "chưa chắc", không có nút tắt (`orphan-unknown`, mục 6.2). Đã thử với `screen` (qa); tmux, Gradle chưa thử vì máy không có.
   - **Mồ côi không có nghĩa là bỏ quên** (2026-12-25): một shell kết thúc thì mọi thứ nó đặt chạy nền đều mất cha. Đó là cách một phiên
     Claude bật dev server, không phải dấu hiệu không ai cần. Vì vậy chỉ thứ **không thể có ai dùng tiếp** mới được mời tắt. Không được loại `.app/` hay `.framework/`: `/usr/bin/python3` thật ra chạy file nằm
     trong `Xcode.app/…/Python3.framework/…/Python.app` — loại hai thứ đó là bỏ sót dev server viết bằng Python.
   - Daemon (watchman, cwd `/`, là job launchd) **không** là mồ côi; quy tắc cho chúng không dựa vào `orphan` (mục 6.2).

Không quy được thì `null`, không đoán. Mỗi owner cộng dồn RAM/CPU cả cây con (`total_*`) và riêng nó (`self_*`).

### 3.5 Tiến trình không đọc được (của hệ thống)

Không có quyền đọc RAM của tiến trình root (đã kiểm: EPERM), mà hog không bao giờ dùng `sudo`. Đã chốt (2026-10-26):

- Lần quét thường gộp chúng thành một dòng **"macOS và dịch vụ hệ thống — {n} tiến trình chưa đo"**, **không có con số**.
  Lý do bỏ phép trừ "RAM toàn máy − tổng đã đo": `footprint` tính cả phần đã nén và đã swap theo kích thước gốc, nên tổng
  footprint có thể **vượt** RAM vật lý — đo ngày 2026-10-26: tổng MEM của `top` cho 361 tiến trình của user là 19,05 GiB, trong
  khi RAM vật lý đang dùng (theo `vm_stat`) là 15,33 GiB, phép trừ ra số âm. Thay vào đó, phần tổng quan hiện trực tiếp các số đo
  được của hệ thống: `wired` và RAM bộ nén chiếm.
- Mở chi tiết dòng đó (nút "Đo chi tiết" trong app, `hog explain system` trong CLI) → gọi
  `top -l 2 -s 1 -stats pid,command,mem,cmprs,cpu` **một lần** (≈ 1,85 s; `top` đọc được cả tiến trình root, đã kiểm) để hiện
  từng tiến trình hệ thống, ghép tên đầy đủ qua `proc_pidpath`. Có giải nghĩa từng tiến trình hệ thống thường gặp (WindowServer,
  kernel_task, mds…) trong danh mục.
- Không có nút dừng nào cho các tiến trình này (cổng G6).

## 4. Định dạng snapshot JSON (`hog --json`)

Đây là **hợp đồng** giữa hog, Claude, hub và app. Quy ước:

- `schema` = `hog.snapshot/1`. Trong cùng số major chỉ **thêm** trường; người đọc bỏ qua trường lạ. Đổi nghĩa hoặc
  xoá trường → tăng major.
- Dung lượng là số nguyên **byte** (`_bytes`), phần trăm là số thực (`_pct`), tỉ lệ 0..1 (`_ratio`), thời gian RFC 3339
  UTC (`_at`), khoảng thời gian là giây (`_s`). Chưa đo được là `null`.
- **Riêng tư:** thư mục home thay bằng `~`; **không có biến môi trường**; `args` cắt 200 ký tự và che giá trị của cờ có
  tên chứa `token|key|secret|password|auth`. hog không tự gửi snapshot ra mạng (xem dòng "Riêng tư, nói rõ" bên dưới).
- ≤ 100 KB: `processes` chỉ gồm tiến trình đáng kể (RAM ≥ 50 MB, CPU ≥ 5 %, đang nghe cổng, hoặc thuộc một item / tổ
  tiên của chúng); phần còn lại gộp vào `other`. `--full` để lấy hết.
- Có sẵn **lời giải nghĩa** (`headline`, `glossary_ids`) để Claude và app nói cùng một giọng (mục 5).
- **Một ngôn ngữ mỗi snapshot**: trường `lang` (`vi`/`en`, theo `--lang` hoặc ngôn ngữ máy); mọi chuỗi lời (`headline.text`,
  `reason`, `effect`, `label` lấy từ danh mục) đã ở ngôn ngữ đó. Khoá máy đọc (`verdict`, `id`…) không dịch.
- **Riêng tư, nói rõ:** hog không tự gửi snapshot đi đâu. Nhưng khi **bạn** hỏi Claude bằng skill trong hub, chính snapshot — gồm tiêu
  đề cửa sổ, tên dự án, cwd — được đưa cho Claude. Giai đoạn 2 không có nút "Hỏi Claude"; "Chép thông tin" chép một item đã làm sạch
  ([thiết kế giai đoạn 2](phase-2-vi.md) mục 3).

Ví dụ rút gọn (dữ liệu giả):

```json
{
  "schema": "hog.snapshot/1",
  "lang": "vi",
  "taken_at": "2026-10-26T03:44:55Z",
  "hog": { "version": "0.2.0", "pid": 4242, "ancestors": [4100, 3990, 3801], "self_footprint_bytes": 31000000 },
  "host": { "os": "darwin", "arch": "arm64", "ncpu": 8, "mem_total_bytes": 17179869184, "uptime_s": 1255000 },
  "memory": {
    "free_bytes": 65000000,
    "compressor_bytes": 5720000000,
    "compressed_stored_bytes": 11130000000,
    "swap_used_bytes": 3292000000,
    "swap_total_bytes": 4294967296,
    "pressure": "normal",
    "wired_bytes": 2731000000,
    "unreadable_process_count": 200,
    "system_detail": null
  },
  "cpu": { "user_pct": 8.5, "sys_pct": 13.1, "idle_pct": 78.4, "load": [1.6, 2.2, 2.7], "thermal": "nominal",
           "top": [ { "id": "system", "label": "macOS and system services", "pct": 49.0, "count": 0 },
                    { "id": "app:visual-studio-code", "label": "Visual Studio Code", "pct": 17.0, "count": 27 } ] },
  "heat": { "chip": "Apple M1 Pro", "key_table": "m1", "keys_verified": true,
            "cpu_avg_c": 52.8, "cpu_max_c": 54.5, "cpu_sensors": 10, "gpu_avg_c": 52.2, "gpu_max_c": 52.9, "gpu_sensors": 2,
            "fans": [ { "index": 0, "rpm": 0, "min_rpm": 1200, "max_rpm": 5779 },
                      { "index": 1, "rpm": 0, "min_rpm": 1200, "max_rpm": 6241 } ] },
  "headline": {
    "level": "ok",
    "text": "Máy chưa thiếu RAM (áp lực: bình thường), nhưng đã nén 10,4 GB dữ liệu (chiếm 5,3 GB RAM) và đẩy 3,1 GB ra ổ đĩa. Có 1 thứ có thể tắt: watchman (giữ 1,3 GB, 11 ngày không ai dùng).",
    "glossary_ids": ["memory-pressure", "compressed-stored", "compressor-occupied", "swap-used"]
  },
  "sensors": [
    { "name": "native-proc", "status": "ok", "took_ms": 2 },
    { "name": "docker", "status": "unavailable", "took_ms": 0, "note": "engine socket missing (engine stopped)" }
  ],
  "owners": [
    { "id": "app:vscode", "kind": "app", "label": "Visual Studio Code", "parent": null,
      "self_footprint_bytes": 1500000000, "total_footprint_bytes": 5200000000, "total_cpu_pct": 6.0 },
    { "id": "vscode:7", "kind": "vscode-window", "label": "web-app (Workspace)", "parent": "app:vscode",
      "project": "web-app", "total_footprint_bytes": 2100000000, "total_cpu_pct": 1.2 }
  ],
  "processes": [
    { "pid": 74939, "ppid": 1, "own": true, "exe": "watchman",
      "started_at": "2026-10-15T08:08:52Z", "age_s": 934563,
      "footprint_bytes": 1380000000, "resident_bytes": 6300000, "resident_ratio": 0.005, "compressed_bytes": null,
      "cpu": { "now_pct": 0.0, "avg_pct": 0.0 },
      "cwd": "/", "project": null, "orphan": false,
      "net": { "listen": [], "established": 0 },
      "catalog_id": "watchman", "owner_id": null, "item_id": "proc:74939:1792051732" }
  ],
  "items": [
    { "id": "proc:74939:1792051732", "kind": "process", "label": "Watchman", "catalog_id": "watchman",
      "pids": [74939], "owner_id": null,
      "footprint_bytes": 1380000000, "resident_ratio": 0.005,
      "protection": null,
      "facts": { "orphan": false, "age_s": 934563, "cpu.avg_pct": 0.0, "footprint_bytes": 1380000000, "resident_ratio": 0.005,
                 "net.established": 0, "owner.kind": "none", "owner.busy": false, "watchman.subscriptions": 0,
                 "launchd.label": "com.github.facebook.watchman", "launchd.restarts_after_stop": false } }
  ],
  "findings": [
    { "item_id": "proc:74939:1792051732", "verdict": "may-stop", "confidence": "high",
      "rules": ["watchman-no-subscribers", "dormant-large"],
      "reason": "Watchman chạy 11 ngày, không công cụ nào đăng ký theo dõi, giữ 1,3 GB nhưng chỉ 6 MB còn nằm trong RAM — tức là lâu rồi không ai đụng tới.",
      "evidence": { "watchman.subscriptions": 0, "resident_ratio": 0.005, "age_s": 934563, "footprint_bytes": 1380000000 },
      "unmeasured": [],
      "stop": { "strategy": "watchman-shutdown", "respawns": "on-demand",
                "effect": "Tắt không mất dữ liệu: lần sau Metro/Jest cần thì nó được bật lại và quét lại thư mục một lần. launchd chỉ bật lại nó khi crash, không khi tắt bình thường." },
      "blocked_by": [] }
  ],
  "warnings": []
}
```

Ghi chú:

- `compressor_bytes` = RAM vật lý bộ nén đang chiếm; `compressed_stored_bytes` = lượng dữ liệu đã bị nén vào đó. Hai số
  cùng được gọi là "RAM nén" ngoài đời nhưng khác nhau, nên tên khác nhau và cả hai đều có giải nghĩa.
- `item_id`: `proc:<pid>:<giờ khởi chạy epoch>`, `claude:<pid>`, `ctr:<id 12 ký tự>`. **Danh tính gồm giờ khởi chạy**
  để PID bị tái sử dụng không bị nhầm (mục 8, G3).
- `facts` là **toàn bộ** thứ quy tắc được phép đọc (mục 6); mỗi fact là số đo hoặc `null`.

### Item và hành động

| `kind` | Là gì | Dừng được bằng hog? |
| --- | --- | --- |
| `process` | một tiến trình (kèm con trực tiếp cùng nhóm) | có — chiến lược `signal` hoặc chiến lược riêng của danh mục |
| `claude-session` | một tiến trình `claude` có `sessions/<pid>.json` | giai đoạn 1: chỉ `manual` (đóng tab); nhắm thẳng SIGTERM vẫn phải qua G2 |
| `container` | một container Docker/OrbStack | có — chiến lược `docker-container` (mục 8, G5) |
| cửa sổ / app (là *owner*, không phải item) | — | **không**: hog chỉ nói "đóng cửa sổ X trong VS Code" |

## 5. Tầng giải nghĩa — trả lời "số này nghĩa là gì?"

Đây là phần thay Activity Monitor cho người không đọc được số. Ba thành phần, đều là **dữ liệu**.

**Song ngữ Việt + Anh** (đã chốt 2026-10-26): mọi chuỗi người đọc thấy — câu một dòng, bảng thuật ngữ, `summary`/`stop_effect` của
danh mục, `reason` của quy tắc, nhãn giao diện — có cả `vi` và `en`. Ngôn ngữ theo ngôn ngữ của máy, đổi được bằng tuỳ chọn
(`hog --lang vi|en`, cài đặt trong app). Thiếu bản dịch của một mục → dùng ngôn ngữ còn lại và báo trong `warnings`;
`hog catalog check` báo mục thiếu bản dịch. JSON giữ khoá máy đọc (`verdict`, `id`…) không dịch; chỉ phần lời được dịch.

### 5.1 Câu trả lời một dòng (`headline`)

Dòng đầu tiên của CLI và của app luôn là **một câu bằng lời**, rồi mới tới số. Câu được ghép từ các mẫu trong
`explain/headline.json` theo mức áp lực và các finding, ví dụ:

| Tình huống | Câu (mẫu) |
| --- | --- |
| áp lực bình thường, không có đề xuất | "Máy đang đủ RAM. Nặng nhất: {owner} ({size})." |
| áp lực bình thường, có đề xuất | "Máy chưa thiếu RAM, nhưng có {n} thứ có thể tắt: {list}." (không hứa "rảnh X GB": thứ ngủ đông như watchman giữ 1,3 GB nhưng chỉ 6 MB còn trong RAM, tắt đi trả lại RAM thật ít hơn nhiều) |
| áp lực cảnh báo | "Máy đang thiếu RAM: đã nén {compressed_stored} dữ liệu và đẩy {swap} ra ổ đĩa, nên chậm. Ăn nhiều nhất: {top3}." |
| áp lực nghiêm trọng | "Máy đang thiếu RAM nặng. Nên đóng bớt: {list theo mức an toàn}." |

Quy tắc viết (cả `vi` và `en`): lời thường, số làm tròn kiểu người đọc (`1,3 GB`, `11 ngày`), **không thuật ngữ nếu không kèm giải
nghĩa**, không kết luận nào thiếu số đo đứng sau.

### 5.2 Bảng thuật ngữ (`explain/glossary/<id>.json`)

Mỗi con số mà hog hiển thị gắn với **một mục giải nghĩa**; trong app có dấu `?` cạnh số, trong CLI có `hog explain <thuật ngữ>`.
Test bắt buộc: mọi số hiển thị đều có mục trong bảng (mục 10).

```json
{
  "id": "resident-ratio",
  "activity_monitor": null,
  "name": { "vi": "Phần còn nằm trong RAM", "en": "Share still in RAM" },
  "plain": {
    "vi": "Trong số RAM một chương trình đang giữ, bao nhiêu phần thật sự còn nằm trong RAM. Phần còn lại đã bị macOS nén hoặc đẩy ra ổ đĩa để nhường chỗ.",
    "en": "Of the memory a program holds, how much is actually still in RAM. The rest has been compressed or swapped out by macOS to make room."
  },
  "how_to_read": {
    "vi": "Gần 100 %: gần như chưa bị chuyển đi phần nào. Thấp: máy thiếu RAM, hoặc nó đang nghỉ. Thứ đang dùng cũng có thể xuống dưới 10 %.",
    "en": "Near 100 %: next to nothing was moved away. Low: the machine is short of RAM, or the program is resting. One in use may be below 10 % as well."
  },
  "act": {
    "vi": "Chỉ con số này thì chưa nói được có ai dùng không: xem thêm kết nối và CPU. Thấp mà thuộc app bạn đang mở thì chỉ là app đó đang nghỉ.",
    "en": "By itself it does not say whether somebody uses it: look at the connections and the CPU, too. Low but part of an app you have open just means that app is idle."
  },
  "provenance": { "source": "measured", "verified": true }
}
```

Bộ khởi đầu, kèm tên tương ứng trong Activity Monitor để bạn đối chiếu được. Cột "Activity Monitor" là theo tài liệu
của Apple và hiểu biết chung, **chưa đối chiếu bằng mắt trên máy** → `verified: false` cho tới khi đối chiếu ở giai đoạn 1:

| id | Tên trong hog | Activity Monitor | Ý chính (rút gọn) |
| --- | --- | --- | --- |
| `memory-pressure` | Áp lực bộ nhớ | Memory Pressure (biểu đồ xanh/vàng/đỏ) | **Số duy nhất cho biết máy có thiếu RAM không.** Xanh là ổn, kể cả khi "RAM đã dùng" gần đầy. |
| `memory-used` | RAM đang dùng | Memory Used | macOS cố ý dùng gần hết RAM để chạy nhanh; con số này cao **không** có nghĩa là thiếu. |
| `footprint` | RAM của chương trình | cột Memory | RAM một chương trình thật sự chiếm, **tính cả phần đã bị nén**. Đây là số để so ai ăn nhiều. |
| `resident-ratio` | Phần còn nằm trong RAM | (không có) | Xem ví dụ trên. |
| `compressed-stored` | Dữ liệu đã nén | (chưa rõ — xem dưới) | Lượng dữ liệu của các chương trình mà macOS đã nén lại thay vì ghi ra ổ đĩa ("Pages stored in compressor"). Nhiều = máy đang chật, đang phải xoay xở. |
| `compressor-occupied` | RAM bộ nén chiếm | (chưa rõ — xem dưới) | RAM thật mà phần dữ liệu đã nén đang chiếm ("Pages occupied by compressor", khớp `top`), thường bằng khoảng một nửa số trên. |
| `swap-used` | Đẩy ra ổ đĩa | Swap Used | Phần RAM bị chuyển ra SSD. Cao + áp lực vàng/đỏ = nguyên nhân máy ì. |
| `cached-files` | Bộ đệm file | Cached Files | RAM tạm giữ nội dung file để mở lại nhanh; macOS **tự trả lại ngay** khi cần. Không phải vấn đề. |
| `wired` | Bộ nhớ hệ thống cố định | Wired Memory | Của nhân macOS, không nén được, không tắt được. Không cần quan tâm. |
| `app-memory` | RAM của các app | App Memory | Tổng RAM các chương trình dùng. |
| `cpu-pct` | CPU | % CPU | 100% = một nhân chạy hết sức; máy 8 nhân tối đa 800%. Chỉ đo được tiến trình của user; phần còn lại là "macOS và dịch vụ hệ thống". |
| `cpu-machine` (2026-10-27) | CPU cả máy | CPU Load (% User + % System) | Phần trăm tổng sức mọi nhân; cao kéo dài là lý do hay gặp nhất khiến máy nóng. |
| `thermal-state` (2026-10-27) | Nhiệt | — | macOS tự đánh giá máy có phải giảm tốc vì nóng không: bình thường / ấm / nóng / rất nóng. Không phải số đo độ nóng — 89 °C, quạt 2/3 sức vẫn `nominal` (đo 2026-10-27). Số độ C ở `temperature`. |
| `temperature` (2026-10-27) | Nhiệt độ | — | °C trung bình các nhân CPU, từ cảm biến SMC **không chính thức** (Apple không công bố mã, hog dùng bảng theo đời chip). Chữ đi kèm là **quạt đang quay bao nhiêu % sức** (số đo, không có ngưỡng °C tự đặt); macOS báo nóng/rất nóng thì là chữ của macOS (khớp với số), giải nghĩa nói "có thể giảm tốc". Ô "Nhiệt" của app mở mục này kèm CPU trung bình/nóng nhất, GPU, từng quạt (vòng/phút, % sức) và nguồn số liệu. |
| `fans` (2026-10-27) | Quạt | — | Vòng/phút từ SMC và % so với mức cao nhất của chính quạt đó (`F<n>Mx`); Apple Silicon thường để quạt đứng (0) khi mát, MacBook Air không có quạt. hog chỉ đọc, không điều khiển quạt. |
| `cpu-avg` | CPU trung bình từ lúc chạy | (không có; gần với CPU Time / tuổi) | Thấp suốt nhiều giờ = chương trình gần như không làm gì. |
| `orphan` | Mồ côi | (không có) | Chương trình mà thứ đã mở nó (terminal, editor) đã tắt, nhưng nó vẫn chạy. Chưa có nghĩa là bỏ quên. |
| `idle-session` | Phiên Claude rảnh | (không có) | Phiên không làm gì từ {time}. Phiên rảnh lâu vẫn giữ RAM. |
| `real-private-shared` | — | Real Mem, Private Mem, Shared Mem, Purgeable | Các cột chi tiết của Activity Monitor; hog **không dùng** để quyết định và giải thích vì sao dùng `footprint` thay vào. |

Cột **Compressed** của Activity Monitor ứng với số nào trong hai số nén ở trên thì **chưa biết**; đối chiếu bằng mắt ở bản chạy
đầu tiên rồi ghi vào cột "Activity Monitor". Tới lúc đó hog luôn hiện **cả hai số cạnh nhau** (`10,4 → 5,3 GB`) để không bao giờ
có một con số lệch Activity Monitor mà không giải thích được.

**Cách viết (2026-10-27, chủ dự án: *"đang giải thích kiểu hàn lâm kỹ thuật quá mình đọc vẫn chưa hiểu lắm … nên gạch đầu dòng hoặc
chia đoạn ra"*):** lời thường, câu ngắn; từ nghề chỉ khi không tránh được và giải thích ngay. Mỗi **ý một dòng** (`\n` trong chuỗi):
một ý → đoạn văn, nhiều ý → gạch đầu dòng (app: `Points`; CLI: "• " dưới tiêu đề). Áp cho `plain`, `how_to_read`, `act`, `summary`,
`stop_effect` và `reason`; test chặn: 1–4 ý, mỗi ý ≤ 150 ký tự, vi và en cùng số ý. Ô giải nghĩa của app hiện cả ba phần, có tiêu đề
"Đọc thế nào" / "Nên làm gì" (trước đây `act` không hiện trong app).

### 5.3 Mô tả theo danh mục và quy tắc

Lời giải thích của một finding ghép từ `reason` của quy tắc (dẫn số đo, mục 6; nhiều quy tắc → mỗi quy tắc một ý) + `summary` /
`stop_effect` của mục danh mục (mục 7). Trang của một thứ trong app chia phần có tiêu đề: là gì · số đo · "Vì sao nên tắt" · "Nếu tắt". Nhờ vậy câu trả lời luôn có đủ ba ý: **nó là gì · vì sao hog nghĩ có thể tắt · tắt thì mất gì**.

## 6. Tầng 2 — Quy tắc

Quy tắc là **dữ liệu** (`rules/<id>.json`). Ngôn ngữ cố ý nhỏ: không biểu thức tự do, không lệnh, chỉ so trường với hằng.

```json
{
  "id": "orphan-quiet",
  "applies_to": ["process"],
  "class": "advice",
  "verdict": "may-stop",
  "when": { "all": [
    { "fact": "catalog.family",   "in": ["language-server", "editor"] },
    { "fact": "orphan",           "eq": true },
    { "fact": "queue.job",        "eq": false },
    { "fact": "tree.established", "eq": 0 },
    { "fact": "age_s",            "gte": 3600 },
    { "any": [ { "fact": "tree.cpu_now_pct", "lt": 5 },
               { "all": [ { "fact": "tree.cpu_now_pct", "exists": false }, { "fact": "tree.cpu_avg_pct", "lt": 1.0 } ] } ] },
    { "fact": "tree.sessions",    "eq": 0 },
    { "fact": "tree.partner",     "eq": false },
    { "any": [ { "fact": "tree.wrote_s", "exists": false }, { "fact": "tree.wrote_s", "gte": 3600 } ] }
  ] },
  "reason": {
    "vi": "Cửa sổ hay app đã mở nó đã tắt, nên không còn ai dùng được nó nữa. Nó chạy đã {age_s}.",
    "en": "The window or app that started it has closed, so nobody can use it any more. It has run for {age_s}."
  }
}
```

- `when`: `all` / `any` / `not` lồng nhau; toán tử `eq, ne, gt, gte, lt, lte, in, exists`.
- `fact`: một khoá trong `items[].facts`. Fact giai đoạn 1: `orphan`, `age_s`, `cpu.now_pct`, `cpu.avg_pct`, `footprint_bytes`,
  `resident_ratio`, `net.established`, `net.listen_count`, `owner.busy`, `owner.idle_s`, `owner.kind`, `catalog.family`,
  `siblings.same_catalog_other_windows`, `container.restart_count`, `container.restart_policy`, `container.state`,
  `container.uptime_s`, `container.connections`, `watchman.subscriptions`, `catalog.detached`, `launchd.label`, `launchd.restarts_after_stop`,
  `session.busy`, `session.idle_s`, `self.ancestor`, `own` (uid của tiến trình = uid của
  người chạy hog), `exe.name` (tên file thực thi), `exe.macos` (dưới `/System` hoặc `/Library/Apple`: chính macOS), `exe.system` (đường dẫn thực thi dưới `/System`, `/bin`, `/sbin`, `/usr/bin`, `/usr/sbin`, `/usr/libexec`,
  `/usr/lib`, `/usr/share`, `/Library/Apple`; **không** gồm `/usr/local` — nơi công cụ của user như `/usr/local/go/bin/go` hay Node cài
  bằng pkg nằm).
  Từ 2026-12-25: `tree.established`, `tree.cpu_avg_pct` (kết nối và CPU trung bình của tiến trình **cùng mọi thứ dưới nó**, tính cả tiến trình con đã xong: `ri_child_user_time`), `tree.cpu_now_pct` và
  `tree.footprint_bytes` (CPU lúc này và RAM của cả cây đó: `uv` 20 MB mở một Python 3 GB thì dòng của nó phải nói 3 GB), `session.commands` (số lệnh mà phiên Claude đang có chạy, kể cả chạy nền), `tree.sessions` (số phiên Claude nằm trong cây đó, biết qua file phiên **hoặc** qua chương trình khớp mục `claude-code-session`: phiên có thư mục cấu hình riêng thì không để file ở chỗ hog nhìn; `null` khi không thấy phiên nào mà cũng không đọc được thư mục phiên), `tree.partner` (ngoài cây đó còn
  ai đang nói chuyện, hay nối vào được, không: language server mở qua một script trung gian thì mồ côi mà vẫn trả lời editor. `true` khi có process ngoài cây cầm đầu kia của một pipe hay unix socket, kể cả đầu mà chính cây đó cũng giữ một bản (phải nhìn mọi process, đo được 5–6 ms với 909 process); và khi cây đó đang **nghe** một cổng hay
  unix socket. `null` khi không xem được, hoặc nó đang mở một FIFO hay terminal: đầu kia có thể có người mà macOS không nói. Socket tới daemon của macOS (`/var/run/`) không tính. Xem cho thứ sắp được gợi ý và cho **mọi** thứ `by-parent` đã mồ côi, vì cách dừng nó đổi theo câu trả lời: mục 7), `tree.wrote_s` (giây từ lần cuối một file mà cây đó đang mở để ghi đổi nội dung; `null` khi không mở file nào để ghi; chỉ đọc cho
  thứ sắp được gợi ý, vì phải hỏi macOS từng file đang mở), `queue.job` (thuộc
  một job **đang chạy hoặc đang chờ** trong queue của hog: cây của lệnh, thứ còn ở lại nhóm tiến trình của nó khi cha ở giữa đã thoát, và **mọi thứ bọc ngoài job** — script đang đợi tới lượt, phiên đã
  gọi nó — vì dừng những thứ đó là dừng luôn job; `null` khi không đọc được thư mục phiếu, hoặc phiếu của một người canh còn sống mà hog không hiểu).
  Thêm fact = thêm code cảm biến; thêm quy tắc = thêm file.
- `reason` là mẫu có `{fact}`; câu giải thích **phải dẫn ra con số đã đo**, viết theo luật của mục 5.1.

### 6.1 Ngữ nghĩa ba giá trị (chỗ thực thi luật "đo, không suy")

Mỗi điều kiện cho `true`, `false` hoặc **`unknown`** (fact là `null`). Hai lớp quy tắc:

| Lớp | Tạo ra | Điều kiện `unknown` thì… | Vì sao |
| --- | --- | --- | --- |
| `advice` | một **finding**, verdict `may-stop`, `watch` hoặc `info` | **không kích hoạt**; fact thiếu ghi vào `unmeasured` | thiếu số đo thì không được kết luận "không dùng" |
| `protect` | một **bảo vệ** gắn vào item (`item.protection`) | **kích hoạt** (coi như có thể đang dùng) | không biết ai đang dùng thì phải bảo vệ |

Mức bảo vệ (`level`):

- `hard` — hog **không dừng được** (cổng G1, G6). `may-stop` của item bị hạ thành `info` kèm lý do.
- `soft` — dừng được nhưng **phải có người xác nhận, thấy tên chủ sở hữu** (G2). `may-stop` hiển thị thành `ask`:
  "có dấu hiệu không dùng nhưng thuộc phiên/cửa sổ khác — hỏi chủ trước". Đây là nhãn "đừng đụng".

Kết hợp theo logic ba giá trị Kleene: `all` = false nếu có một false, ngược lại unknown nếu có một unknown; `any` đối xứng;
`not unknown` = unknown. Quyết định `unknown` → kích hoạt hay không chỉ áp dụng **ở kết quả cuối** của `when`, không ở từng lá —
nên `not` không thể lật một số đo thiếu thành bằng chứng.

Thứ tự hiển thị: `may-stop` / `ask` > `watch` > `info`. **Mọi** quy tắc đã kích hoạt đều được liệt kê. `confidence` = số
**phép đo độc lập** ủng hộ kết luận (1 → `low`, 2 → `medium`, ≥ 3 → `high`).

### 6.2 Bộ quy tắc khởi đầu

| Quy tắc | Lớp / verdict | Điều kiện (rút gọn) |
| --- | --- | --- |
| `protect-self` | protect, `hard` | item là hog, hoặc tổ tiên của hog (shell, phiên Claude đang gọi hog, cửa sổ chứa nó) |
| `protect-foreign` | protect, `hard` | `own` = false **hoặc** `exe.macos` = true **hoặc** `exe.name` ∈ {`launchd`, `WindowServer`, `kernel_task`} **hoặc** (`exe.system` = true **và** là job launchd). Tiến trình của macOS chạy bằng uid của user (Dock, cfprefsd… dưới `/System`) được bảo vệ nhờ `exe.macos`. Công cụ dưới `/usr/bin`, `/bin` mà user tự chạy từ shell (tunnel `ssh -N -L`, `python3 -m http.server`) **không** bị chặn cứng — khi chạy thật, bản đầu chặn cả `/bin/sleep` do user chạy, nên không dừng được đúng loại mồ côi cần bắt |
| `protect-busy-owner` | protect, `soft` | (`applies_to`: `process`, `container`) có owner (`owner.kind` ≠ `none`) và (`owner.busy` là true **hoặc unknown**, hoặc `owner.idle_s` < 600). Mồ côi không owner → `owner.busy` = false. Cửa sổ VS Code chưa có số đo bận/rảnh → `unknown` → tiến trình con được bảo vệ mức `soft` |
| `protect-queue-job` (2026-12-25) | protect, `soft` | `queue.job` là true **hoặc unknown**. Muốn dừng thì dừng cả job ở queue |
| `orphan-quiet` | advice, `may-stop` | họ `language-server` hoặc `editor` (thứ chỉ nói chuyện với đúng cửa sổ đã mở nó) + mồ côi + không thuộc job nào của queue + 0 kết nối + `tree.partner` = false (không ai ở đầu kia, và không ai nối vào được) + không có phiên Claude nào bên dưới + tuổi ≥ 1 giờ + CPU lúc này < 5 % (không đo được thì trung bình < 1 %) + không ghi vào file nào trong 1 giờ qua. Kết nối và CPU tính cho **cả cây**: máy chủ mở một tiến trình cho mỗi khách thì chính nó gần như không làm gì. CPU là của **lúc này**, không phải trung bình từ lúc mở: thứ từng làm việc 6 phút rồi mất cửa sổ thì vẫn là bỏ quên |
| `orphan-tool` (2026-12-25) | advice, `watch` | mồ côi, không job, 0 kết nối, tuổi ≥ 1 giờ, CPU lúc này < 5 % (không đo được thì trung bình < 10 %), không ghi file trong 1 giờ qua, trên **mọi thứ khác có trong danh mục** (dev server, Metro, `tsc --watch`, `pnpm dev`…), cả cây ≥ 50 MB. Điện thoại đang ngủ hay tab vừa đóng trông giống hệt "không ai dùng", mà hog chỉ nhìn một lần: chỉ hiện, không có nút dọn. Daemon cố ý tách (`catalog.detached`) thì không hiện, trừ cơ sở dữ liệu có cả cây ≥ 500 MB |
| `orphan-unknown` (2026-12-25) | advice, `watch` | cùng các dấu hiệu đó trên thứ **không** có trong danh mục, cả cây ≥ 50 MB. hog không biết nó là gì thì không nói được là bỏ quên: chỉ hiện, không có nút tắt |
| `orphan-busy` (2026-12-25) | advice, `watch` | mồ côi, không job, 0 kết nối, CPU của cả cây lúc này ≥ 5 %, **và** tuổi ≥ 1 giờ với trung bình ≥ 10 % một nhân, hoặc (2027-01-02) tuổi ≥ 30 phút với trung bình ≥ 80 %: thứ mồ côi mà vẫn chiếm máy. Có thể là việc của ai đó (một lượt huấn luyện để chạy nền trông giống hệt một bài thử treo), nên cũng chỉ hiện, và câu nói ra cả hai khả năng. Không áp cho họ `language-server` và `editor`. Trung bình là số duy nhất biết về quá khứ, nên câu nói "trung bình", không nói "đều" hay "suốt" (từng có một dòng vừa ghi "vẫn dùng đều… hog không gợi ý dọn" vừa có nút "Dọn", trên thứ đã nằm im nhiều giờ) |
| `dormant-large` | advice, `watch` | `footprint_bytes` ≥ 500 MB, `resident_ratio` < 0,1, tuổi ≥ 1 giờ, `cpu.now_pct` < 5 và 0 kết nối — "chiếm nhiều mà phần lớn đã bị macOS nén hay chuyển ra ổ đĩa". Câu nói chỉ nói đúng thế: đo 2026-12-25, một extension host đang phục vụ bốn phiên Claude cũng chỉ còn 8,3 % trong RAM (bằng chứng độc lập, cộng thêm vào `confidence` của các đề xuất khác) |
| `claude-session-abandoned` | advice, `may-stop` | `claude-session`, `session.busy` = false, `session.idle_s` ≥ 7200, RAM ≥ 100 MB, `session.commands` = 0 (không lệnh nền nào của nó còn chạy) và `queue.job` = false — chiến lược `manual` (đóng tab). Item `claude-session` **không** chịu `protect-busy-owner` (`applies_to` của quy tắc đó là `process`, `container`) mà chịu `protect-busy-session` bên dưới: cửa sổ VS Code chứa phiên luôn `unknown`, nếu xét thì mọi phiên đều bị bảo vệ (qa: 11 phiên trên máy là con của ba extension-host — 6, 4 và 1 phiên) |
| `protect-busy-session` | protect, `soft` | `claude-session` và (`session.busy` là true **hoặc unknown**, hoặc `session.idle_s` < 600) |
| `container-crash-loop` | advice, `may-stop` | `restart_count` ≥ 10 **và** `state` = `restarting` **và** `connections` = 0. Vừa chạy lại được vài phút thì không tính: có thể là lần sửa cuối cùng đã đúng |
| `container-restart-high` | advice, `watch` | `restart_count` ≥ 10 — luôn hiện để người xem log, kể cả khi `connections` là `null` |
| `container-no-clients` | advice, `watch` | đang chạy, `connections` = 0 (chưa đủ để kết luận khi chưa có lịch sử) |
| `watchman-no-subscribers` | advice, `may-stop` | catalog `watchman`, `watchman.subscriptions` = 0, tuổi ≥ 1 giờ. **Không** đòi `orphan`: watchman là daemon, cha luôn là PID 1 và cwd `/` |
| `launchd-restarts` | advice, `info` | `launchd.restarts_after_stop` = true, `footprint_bytes` ≥ 100 MB, `exe.system` = false (Finder, ControlCenter… không bao giờ bị dừng, dòng này với chúng là nhiễu) — "launchd sẽ bật lại nó nếu chỉ dừng". Việc **không gửi tín hiệu** cho job như vậy nằm trong code dựng kế hoạch dừng (mục 8), không trong quy tắc: kế hoạch tụt về hướng dẫn (ví dụ `launchctl bootout gui/<uid>/<label>`). Giai đoạn 1 hog **không** gỡ job launchd |
| `duplicate-language-server` | advice, `info` | `catalog.family` = `language-server`, `orphan` ≠ true hoặc chưa đo (thứ mồ côi không thuộc cửa sổ nào) và `siblings.same_catalog_other_windows` ≥ 1 |
| `memory-heavy` | advice, `watch` | `footprint_bytes` ≥ 1 GiB |
| `cpu-heavy` (2026-10-27) | advice, `watch` | `cpu.now_pct` ≥ 80 (% một nhân) **và** `cpu.avg_pct` ≥ 10 — không kích hoạt khi chưa đo CPU (`--fast`) |

**"Nên tắt"** (`Overview.cleanups`; tới 2026-12-26 tên là "Nên dọn") là những thứ **có vẻ không còn ai cần**, không phải mọi thứ hog có điều để nói. Không vào danh sách này: thứ thuộc một job của queue; thứ hog vốn không được
dừng (bảo vệ `hard`), trừ khi cách tắt là người tự đóng; và thứ chỉ to hoặc chỉ đang bận (`memory-heavy`, `cpu-heavy`), vì điều đó đã có ở "Đang chạy" và không nói gì về việc có ai dùng hay không. Hai ngoại lệ
của câu cuối: thứ mồ côi mà không ai nối tới qua mạng **và đã chạy từ 30 phút** (2027-01-02; trước đó không xét tuổi, nên một lệnh `nohup … &` mới 2 phút đã vào danh sách chỉ vì đang bận. Họ `language-server` và `editor` thì không đòi tuổi: cửa sổ dùng chúng đã đóng), và thứ chạy trên nửa nhân suốt hơn 30 phút mà chủ của nó không bận (giống treo hơn là đang làm).

Trong danh sách đó **chỉ `may-stop` mới có nút tắt** và mới tính vào "đang giữ …" ở đầu mục (`Cleanup.isSure`); `ask` và `watch` là "chưa chắc", app chỉ cho xem, `hog` chỉ tới `hog explain`. Cơ sở dữ liệu (`postgres`, `mysqld`,
`redis-server`, `mongod`) nằm trong danh mục với `detached_by_design`: chúng được bật để ở lại, nên im lâu không phải là dấu hiệu bị quên. **Mặc định khi nghi ngờ là "chưa chắc"**: mời tắt nhầm một thứ đang có người
dùng tệ hơn nhiều so với bỏ sót vài trăm MB. Dòng đó nói thứ ấy **chạy** được bao lâu, không nói nó "rảnh" bao lâu: hog chỉ nhìn một lần nên không biết lần cuối có người dùng là khi nào.

Ngưỡng 2 giờ của `claude-session-abandoned` là **đề xuất** (phiên bị bỏ quên đo được rảnh 178–331 phút, phiên đang làm việc
cách 3 phút). Ngưỡng 0,1 của `dormant-large` cũng là đề xuất, từ một điểm đo (watchman 0,005, phiên Claude đang chạy 0,85).

**Giới hạn của giai đoạn 1:** chưa có lịch sử nên "im lâu" đo bằng thế thay: tuổi, CPU trung bình cả đời, kết nối hiện tại,
`resident_ratio`, `idle_s` của phiên Claude. `confidence` phản ánh đúng số phép đo; kết luận mạnh hơn chờ giai đoạn 3.

### 6.3 Ghi đè cục bộ

`~/.config/hog/rules.d/*.json` nạp sau bộ có sẵn; **cùng `id` thì bản cục bộ thắng** — chỗ Claude thêm/chỉnh quy tắc theo ca
thực tế mà không cần bản mới. Mọi file qua kiểm tra nghiêm ngặt (`hog rules check`): khoá lạ, toán tử lạ, `fact` không
tồn tại → **bỏ qua file đó**, báo trong `warnings` kèm đường dẫn + lý do; không bao giờ làm hog dừng chạy. Quy tắc cục bộ
**không được hạ** hay tắt một bảo vệ `hard`.

Cùng cách đọc cho mọi loại dữ liệu (`catalog`, `rules`, `explain`, `smc`, và của hàng chờ: `queue`, `outside`, `calm`; `DataSource` trong `Data/DataFile.swift`): một
`*.json` **không đọc được** cũng bị bỏ qua kèm cảnh báo nói lý do, như file JSON hỏng — không quyền đọc, symlink treo, thư mục,
không phải file thường (FIFO, thiết bị: mở không chặn nên không treo hog), lớn hơn 1 MiB (file có sẵn lớn nhất ~3 KB). Thư mục `<loại>.d` (kể cả `explain.d`) có mà không liệt kê được (không quyền, symlink treo, là file) → một cảnh báo cho cả thư mục.
`explain.d/headline.json` cục bộ không đọc được → cảnh báo rồi dùng bản có sẵn. Bảng khoá SMC: mỗi danh sách `cpu_keys` /
`gpu_keys` đọc tối đa 64 khoá (mỗi khoá một lệnh SMC mỗi lần quét, ~220 µs; bảng có sẵn nhiều nhất 16), thừa → cảnh báo, bỏ phần sau.

## 7. Tầng 2 — Danh mục

Một mục = một file `catalog/<id>.json`: "đây là cái gì, tắt thì sao" thành dữ liệu cho người và Claude đọc.

```json
{
  "id": "watchman",
  "name": "Watchman",
  "family": "file-watcher",
  "summary": {
    "vi": "Dịch vụ theo dõi thay đổi file của Meta; Metro/Jest dùng nó để biết file nào vừa sửa. Giao tiếp qua unix socket nên không có cổng TCP.",
    "en": "Meta's file-watching service; Metro/Jest use it to learn which files changed. Talks over a unix socket, so it has no TCP port."
  },
  "stop_effect": {
    "vi": "Tắt không mất dữ liệu: lần sau có công cụ cần, nó được bật lại và quét lại thư mục một lần. Trên macOS nó thường chạy như job launchd do chính nó tạo, chỉ được bật lại khi crash (đã đọc cấu hình và thử bằng job cùng cấu hình).",
    "en": "Stopping loses no data: the next tool that needs it starts it again and re-crawls once. On macOS it usually runs as a launchd job it created itself, restarted only after a crash (config read and tested with an identical job)."
  },
  "respawns": "on-demand",
  "stop": { "strategy": "watchman-shutdown" },
  "match": [ { "exe": "watchman" } ],
  "provenance": { "added": "2026-10-15", "source": "measured", "verified": true }
}
```

- `match`: **một** phần tử khớp là đủ; trong một phần tử **mọi** điều kiện phải đúng. Điều kiện: `exe` (so tên file từ đường dẫn thực thi đã resolve — `proc_pidpath`, không phải `argv[0]`: qa thấy `screen` có
  `argv[0]` = `/usr/bin/SCREEN` còn `proc_pidpath` = `/usr/bin/screen`), `exe_path_contains`,
  `args_contains`, `script_contains`, `parent_catalog`, `listens_port`, `container_image` (`""` = mọi container), `vscode_role` (vai trò trong `code --status`:
  file watcher, pty host và shared process của VS Code có **tham số giống hệt nhau**, chỉ phân biệt được bằng vai trò).
  `args_contains` phải là một đoạn đường dẫn hay lệnh con của đúng công cụ đó (`/vite/bin/`, `react-native start`), không phải một từ trần: `vite` khớp cả `invite-service` và `vitest`.
  `script_contains` chỉ so với **file mà chương trình chạy** (đối số đầu tiên không phải cờ; `-e`, `-p`, `-c` thì không có file nào), dấu cách ở cuối nghĩa là hết tên file.
  Mục nào thuộc họ `language-server` (thứ hog mời tắt) thì phần tử nào cũng phải có `exe` và `script_contains`; họ `editor` thì `vscode_role`, hoặc chương trình riêng của VS Code cùng một cờ của nó. Vì `bash -c 'while pgrep -f tsserver.js …'`, rồi tới
  `node tsreplay.js … /typescript/lib/tsserver.js --cpuprofile` (việc đo của người dùng), từng bị nhận là TypeScript server và có nút "Tắt". Nhiều mục cùng khớp → mục nhiều điều kiện hơn thắng; bằng nhau thì mục có chuỗi khớp dài hơn (đặc thù hơn) thắng, rồi tới id.
- `name`: **thuật ngữ**, giống nhau ở hai ngôn ngữ ("TypeScript server", "VS Code extension host"); giải nghĩa bằng lời thường nằm ở `summary`.
- `detached_by_design` (bool, mặc định `false`): thứ người dùng **cố ý** để chạy nền tách khỏi shell (tmux, screen, Gradle daemon). Cho
  fact `catalog.detached` = true, nên hog không nói gì về việc nó mồ côi (mục 3.4). Cũng như mục `respawns: on-demand`, nó phục vụ mọi người gọi tới, nên hàng chờ không tính nó vào lệnh đã khởi động nó
  (`Catalog.isShared`) — trừ họ `build-daemon`: daemon của Gradle làm đúng phần việc của lệnh build đang gọi nó.
- `respawns`: `never` · `by-parent` · `on-demand` · `supervisor`. Dừng thứ `by-parent` là vô ích → hog gợi ý đóng cửa sổ. Trừ khi nó
  **mồ côi** (đo được, mục 3.4): cha đã thoát nên lời khuyên về cha không còn đúng. Khi đó hog xét **còn ai dùng nó không** (`OrphanUse`, từ `tree.partner`, `tree.established`, `tree.sessions`), một chỗ quyết
  trong `CatalogEntry.stopping(orphan:)`, dùng chung cho đề xuất, trang của nó, `hog explain` và `hog stop`:

  | Còn ai dùng | Cách dừng | Câu "Nếu tắt" |
  | --- | --- | --- |
  | Không ai, và luật `orphan-quiet` đã kết luận | `signal`, `respawns: never` | "Không mất gì…" — chỉ ca này được nói vậy |
  | Không ai, nhưng chưa đủ lâu hoặc nó còn đang làm gì đó | `signal`, `never` | cửa sổ đã đóng nên không có gì bật lại; việc đang làm dở sẽ dừng |
  | Có Claude session bên dưới | `manual`: hog không dừng session, cũng không dừng thứ session đang chạy trong đó | đóng session đó trước |
  | Có thứ nối với nó, hoặc nối vào được | `signal`, `by-parent` (không vào "Nên tắt"), **G2 hỏi trước** và nói đúng điều đó | thứ kia sẽ báo lỗi hoặc phải bật lại nó |
  | Có số chưa đo được | như dòng trên | hog không xem được còn ai dùng không |

  Không từ chối hẳn ở hai dòng cuối: extension host nào của VS Code cũng mở sẵn một socket để nghe, nên "nối vào được" gồm cả thứ không còn ai dùng, và hog không phân biệt được hai ca đó.
- `loses_nothing` (bool, mặc định `false`): dừng nó không mất gì và ai cần thì tự bật lại, nên menu dừng nó **một chạm**, không hỏi trước. Chỉ bỏ hộp hỏi: mọi cổng an toàn ở mục 8 vẫn xét, cổng nào
  không cho qua thì hộp hỏi hiện lại kèm lý do (`MenuCleanup.stopsAtOnce`), và chỉ khi hog đã đo được là không ai dùng (`may-stop`). Ghi tên từng mục một; hiện chỉ có `watchman` và `adb-server`.
- `loses`, `keeps` (song ngữ, không bắt buộc, đi cùng nhau): hai dòng "Mất" và "Không mất" của hộp hỏi trước khi dừng. Mục không ghi thì hộp hỏi hiện `stop_effect`; dòng "cần lại thì…" luôn là
  các ý sau ý đầu của `stop_effect`.
- `stop.strategy` **chỉ chọn trong tập có sẵn trong code**: `signal`, `watchman-shutdown`, `docker-container`, `manual`.
  **Danh mục không được chứa lệnh tuỳ ý** — file do Claude hay người viết không bao giờ thành thứ thực thi được.
- `provenance.verified: false` → hog hiện "⚠ chưa kiểm" cạnh mô tả. Danh mục **không được giả vờ chắc chắn**.

Ghi đè cục bộ: `~/.config/hog/catalog.d/*.json`, cùng quy tắc như mục 6.3 (`hog catalog check`). Mục ổn định thì đưa vào repo.

### Danh mục khởi đầu (22 mục)

✔ = đã thấy trên máy; ○ = kiến thức chung, chưa thấy → `verified: false` tới khi gặp thật.

| # | id | Là gì | | # | id | Là gì | |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `vscode-renderer` | vẽ một cửa sổ VS Code | ✔ | 11 | `orbstack-app` | ứng dụng OrbStack (engine tắt riêng được) | ✔ |
| 2 | `vscode-extension-host` | chạy mọi extension của một cửa sổ | ✔ | 12 | `docker-container` | container Docker/OrbStack (mục chung) | ○ |
| 3 | `vscode-file-watcher` | theo dõi file của một cửa sổ | ✔ | 13 | `metro` | bundler React Native | ○ |
| 4 | `vscode-gpu` | tiến trình GPU dùng chung | ✔ | 14 | `next-dev` | `next dev` | ○ |
| 5 | `vscode-pty-host` | giữ các terminal tích hợp | ✔ | 15 | `vite-dev` | dev server Vite | ○ |
| 6 | `tsserver` | language server TypeScript | ✔ | 16 | `adb-server` | cầu nối Android Debug Bridge | ○ |
| 7 | `typings-installer` | tải type cho tsserver | ✔ | 17 | `spotlight-mdworker` | lập chỉ mục Spotlight | ✔ |
| 8 | `pylance` | language server Python | ○ | 18 | `gradle-daemon` | daemon build Gradle, `detached_by_design` | ○ |
| 9 | `claude-code-session` | một phiên Claude Code | ✔ | 19 | `ios-simulator` | CoreSimulator | ○ |
| 10 | `watchman` | theo dõi file, unix socket | ✔ | 20 | `android-emulator` | emulator Android (qemu) | ○ |
| 21 | `tmux-server` | máy chủ tmux, `detached_by_design` | ○ | 22 | `screen` | GNU screen, `detached_by_design` | ✔ (qa) |

Thêm sau bộ khởi đầu: `shell` (shell mở trong terminal); `react-native-bundle` (bước đóng gói JS một lần của React Native qua Re.Pack, ✔); `tsc` (2026-10-27, từ "Chép thông tin": `tsc --noEmit` một phiên Claude chạy; khớp `bin/tsc ` (có dấu cách: không khớp `tsc-alias`, `tsc-watch`), không
khớp `tsserver.js`); `pnpm`, `storybook-dev` (2026-10-27, từ "Chép thông tin": một `pnpm dev` mồ côi và Storybook nó mở;
`pnpm` khớp `bin/pnpm ` hoặc `bin/pnpm.cjs `, không khớp kho `.pnpm/` hay `pnpmfile.js`; `storybook-dev` chỉ khớp `dispatcher.js dev`, không khớp `build`); `jest-worker` (2026-10-27 — tiến trình phụ của Jest/Metro/Next.js, `exe: node` + `args_contains:
"jest-worker/"`, `stop: manual`; từ thông tin "Chép thông tin" user dán vào. `respawns: never`: theo mã nguồn jest-worker (`ChildProcessWorker._onExit`), worker chết vì SIGTERM/SIGKILL không được mở lại, lượt chạy báo lỗi — reviewer đọc, chưa đo, nên `verified: false`).

Pylance chưa có ✔ vì lúc đo nó không chạy (số đo "2 GB + 1,3 GB" là từ lần máy nặng trước).

## 8. Hành động dừng — luật an toàn cứng

Dừng **luôn do hog làm** — nút "Tắt" trong app hoặc `hog stop`. Claude không `kill`/`docker stop` trực tiếp. Các cổng dưới đây
nằm trong `HogCore`, **không có cờ hay nút nào tắt được** (`--yes` chỉ thay câu hỏi xác nhận, không thay cổng).

**Job launchd sẽ bật lại** (`launchd.restarts_after_stop` = true, hoặc `null` — chỉ xảy ra với job mà `launchctl print` lỗi hoặc có semaphore chưa phân loại, xem mục 3.1; tiến trình thường và app GUI là `false`): kế hoạch dừng không gửi tín hiệu mà chỉ hướng dẫn —
dừng thứ sẽ tự bật lại là vô ích, còn gỡ job là thay đổi cấu hình máy, chưa làm ở giai đoạn 1.

**Tắt ≠ xoá.** Không có đường nào thực hiện `rm`, `docker rm`, `volume prune`, `orbctl reset` hay thao tác mất dữ liệu nào.

| Cổng | Điều nó đảm bảo | Khi không đạt |
| --- | --- | --- |
| **G1 — không tự hại** | Đích không là hog, không là tổ tiên của hog (shell, phiên Claude đang gọi hog, cửa sổ chứa nó). | `block` (exit 4) |
| **G2 — thuộc phiên khác thì hỏi** | Đích hoặc tổ tiên thuộc một phiên Claude/cửa sổ/terminal không phải của người gọi, hoặc `owner.busy` ≠ false, hoặc hoạt động trong 10 phút qua → người xác nhận **có thấy tên chủ sở hữu**. | phải xác nhận; CLI không TTY → exit 3 |
| **G3 — danh tính tiến trình** | Danh tính = `(pid, giờ khởi chạy)`. Ngay trước khi gửi tín hiệu, đọc lại và so với cái người xem đã thấy. Lệch → **huỷ**. Với watchman thì hỏi thêm `get-pid`: lệnh `shutdown-server` tắt server mà nó đang nói chuyện, không phải server trong kế hoạch; khác PID → huỷ. | `block` (exit 4) |
| **G4 — dừng nhẹ, không tự SIGKILL** | SIGTERM, chờ tối đa 10 s. Còn sống thì **hỏi lại** trước khi SIGKILL (khác `lps` v0.1.0 tự SIGKILL sau 1 s). | xác nhận lần hai |
| **G5 — container có restart policy** | `always`/`unless-stopped`/`on-failure`: đặt `no` **trước**, đọc lại để **xác nhận** là `no`, rồi mới `stop`. Thất bại ở bước nào → **không stop**. Ghi chính sách cũ để khôi phục. Container chạy với `--rm` thì **không stop**: dừng là engine xoá nó cùng dữ liệu ngoài volume có tên, mà người đồng ý "dừng" chưa hề đồng ý "xoá". | `block` (exit 4) |
| **App đang mở** | Thứ có nhãn launchd `application.…` là app người dùng mở (Dock, Finder, `open`): kế hoạch chỉ là hướng dẫn thoát bằng ⌘Q, vì việc chưa lưu có thể mất. | hướng dẫn |
| **G6 — chỉ thứ của mình** | Không dừng tiến trình của user khác/hệ thống; không bao giờ `sudo`. | `block` (exit 4) |
| **G7 — bằng chứng** | Luôn hiện **kế hoạch** trước: đích, chủ sở hữu, số đo, quy tắc đã kích hoạt, `stop_effect`, việc sẽ làm. Chỉ nhãn "không dùng" khi có bằng chứng đo; dừng thứ chưa có đề xuất, hoặc thứ hog chỉ thấy dấu hiệu mà chưa chắc (`isUnsure`), vẫn được nhưng kế hoạch nói rõ điều đó và luôn hỏi riêng; cách dừng và `stop_effect` khi đó theo danh mục (mục `manual` thì kế hoạch chỉ là hướng dẫn). | hiện kế hoạch rồi hỏi |
| **G8 — nhật ký** | Mỗi lần dừng ghi một dòng JSON vào `~/.local/state/hog/actions.jsonl` (thời điểm, danh tính, kế hoạch, số đo, kết quả cổng, chính sách restart cũ). | không ghi được thì không dừng |

Luồng:

```text
App: bấm "Tắt…"  ─┐                 CLI: hog stop <pid | cổng | item-id | container>
                  └─► HogCore: phân giải đích → dựng kế hoạch (chưa làm gì)
                        → G1, G6 (chặn?) → G2, G3, G7 (cần xác nhận?) → hiện kế hoạch
                          ├─ App: hộp thoại xác nhận (G2 ghi rõ tên chủ sở hữu)
                          ├─ CLI có TTY: hỏi [y/N]
                          └─ CLI không TTY (Claude gọi qua Bash): exit 3 + kế hoạch + plan_id
                               → user đồng ý trong chat → `hog stop --yes --plan <plan_id>`
                                 chỉ chạy nếu trạng thái hiện tại vẫn khớp kế hoạch (G3)
                        → quét lại, dựng lại kế hoạch (`Stopper.renew`): lý do đã nói lúc đồng ý không còn,
                          hoặc có cổng mới phải hỏi → không làm gì, báo "đã đổi"
                          (kế hoạch buộc tắt giữ danh sách câu hỏi đã được trả lời ở kế hoạch SIGTERM: `agreed`;
                          so theo từng lý do đứng sau cổng, `because`, không chỉ theo tên cổng: "thuộc cửa sổ" ≠ "có job của queue")
                        → thực thi → G4/G5 → đọc lại để xác nhận kết quả → G8
```

`plan_id` = băm của **(danh tính đích, hành động)** — không gồm số đo, vì tuổi, CPU, RAM đổi từng giây. Kế hoạch đầy đủ (kèm số đo
lúc hiển thị) được **lưu** ở `~/.local/state/hog/plans/<plan_id>.json`, **hết hạn sau 10 phút**. `--yes --plan` chỉ chạy khi kế hoạch
còn hạn, danh tính vẫn khớp (G3) và các cổng chạy lại vẫn cho qua; nhờ vậy sự đồng ý gắn với **đúng thứ người đã thấy**.

**Leo thang SIGKILL (G4) luôn là một kế hoạch mới**: SIGTERM không đủ → hog dừng lại, trả `exit 3` với `plan_id` **mới** cho hành động
SIGKILL. `--yes` của kế hoạch SIGTERM **không bao giờ** bao luôn SIGKILL — người phải đồng ý lần nữa, đúng câu chốt 3.
Mã thoát CLI: `0` xong · `1` lỗi · `2` dùng sai · `3` cần người xác nhận · `4` bị cổng an toàn chặn.

## 9. Giao diện

### 9.1 CLI `hog`

| Lệnh | Việc |
| --- | --- |
| `hog` / `hog status` | câu trả lời một dòng · dòng tổng quan (áp lực, RAM, nén, swap, CPU) · các owner nặng nhất · các đề xuất. Màu tắt khi không phải TTY hoặc có `NO_COLOR`. |
| `hog --json` | snapshot đầy đủ (mục 4). `--fast` bỏ `code --status`, watchman và mẫu CPU thứ hai (mục 3.1); `--full` không lọc tiến trình. |
| `hog explain <đích \| thuật ngữ>` | một item: mọi fact, quy tắc nào kích hoạt và vì sao, mục danh mục, cổng nào sẽ chặn. Một thuật ngữ: mục giải nghĩa (mục 5.2). |
| `hog ports` · `hog orphans` | giữ tính năng của `lps` v0.1.0: cổng LISTEN gom theo dự án, đánh dấu `[orphan]`. |
| `hog stop <đích>` | mục 8. Thay `lps kill` (không giữ `kill` làm bí danh vì nó mặc định SIGKILL sau 1 s). |
| `hog catalog list\|show\|check` · `hog rules check` | xem, kiểm tra dữ liệu (kể cả bản cục bộ). |
| `hog version` · `hog help` | — |
| `hog run --ram <GB> -- <lệnh>` · `hog queue` (2026-12-24) | chạy một lệnh nặng qua hàng chờ của cả máy, có canh RAM; xem hàng, huỷ một việc. Thiết kế riêng: [run-queue-vi.md](run-queue-vi.md). |

### 9.2 App thanh menu `HogBar` (giai đoạn 1: tối thiểu)

```text
 [mèo chạy — nhanh theo tải; đỏ: hết chỗ cho lệnh nặng, cam: căng hoặc nóng; trên đầu: số lệnh đang chờ]
 ┌────────────────────────────────────────────────────────────┐
 │ Máy chưa thiếu RAM, nhưng có 1 thứ có thể tắt: watchman…   │  ← câu trả lời một dòng
 │ Áp lực ●bình thường ?  Nén 10,4→5,3 GB ?  Ổ đĩa 3,1 GB ?  │  ← mỗi số có "?" → giải nghĩa
 │ ─ Đang ăn nhiều nhất ───────────────────────────────────── │
 │ ▸ Visual Studio Code            5,2 GB                     │  ← mở ra: từng cửa sổ, language server, phiên Claude
 │ ▸ Google Chrome                 1,9 GB                     │
 │ ▸ macOS và dịch vụ hệ thống · 200 chưa đo  [Đo chi tiết]   │
 │ ─ Đề xuất ──────────────────────────────────────────────── │
 │ ● watchman · 1,3 GB · 11 ngày không ai dùng [Vì sao?] [Dừng…] │
 │ ◐ 5 phiên Claude rảnh > 2 giờ · 1,0 GB   [Vì sao?] [Cách đóng] │
 │ ─────────────────────────────────────────────────────────── │
 │ Cập nhật 10:31 · hog đang dùng 31 MB     [Làm mới] [Thoát] │
 └────────────────────────────────────────────────────────────┘
```

- **Lấy mẫu:** khi menu đóng, mỗi 2 s chỉ đọc hàng chờ (vài file nhỏ) và vài số của máy (RAM trống, CPU, nhiệt) cho con mèo. Mở menu → hiện
  ngay bản quét gần nhất, đồng thời quét đầy đủ (~3 s, mục 3.1) rồi cập nhật; riêng hàng chờ đọc mỗi giây. Không quét nền nặng.
- **Lệnh của Claude** (2026-12-24): các lệnh qua hàng chờ của [run-queue-vi.md](run-queue-vi.md), mỗi lệnh có nút dừng / chạy tiếp / chạy trước / huỷ. App chỉ
  đọc thư mục phiếu và ghi cờ như `hog queue …`: app hỏng không ảnh hưởng hàng. Cách hiện: [design-system.md](../design/design-system.md).
- **Tự đo mình:** dòng cuối luôn hiện RAM của chính hog. Mục tiêu ≤ 50 MB (chưa đo — đo ngay khi có bản chạy đầu tiên).
- **"Tắt…"** mở hộp thoại kế hoạch của mục 8 (đích, chủ sở hữu, bằng chứng, tắt thì mất gì) → xác nhận. Thứ có `manual` thì nút là
  "Cách đóng" (chỉ hướng dẫn).
- **"Vì sao?"** mở lời giải thích của finding (mục 5.3).
- Mở cùng máy (`SMAppService`): tuỳ chọn, mặc định tắt.
- Thông báo của macOS chỉ cho việc hog tự làm với một lệnh (tạm dừng, dừng hẳn, chặn).
- Chưa có ở giai đoạn 1: "Hỏi Claude", "Lưu vào danh mục", biểu đồ theo thời gian.

## 10. Kiểm thử và cách xác nhận "xong"

1. **Cảm biến native** — test bằng tiến trình do test tự sinh: đọc đúng cha–con, giờ khởi chạy, cwd; footprint tăng sau khi tiến
   trình con cấp phát bộ nhớ; tiến trình root trả `null` chứ không làm hỏng lần quét.
2. **Parser văn bản** (`lsof`, `code --status`, `watchman`, `vm_stat`, `sessions/*.json`) — fixture đầu ra thật **đã làm sạch** (script
   thay tên/đường dẫn thật bằng tên giả) trong `testdata/`, gồm các ca xấu đã gặp (cột `Mem MB` rác).
3. **Engine quy tắc** — từng toán tử, ngữ nghĩa ba giá trị, mức bảo vệ, file hỏng bị bỏ qua mà không dừng chương trình.
4. **Giải nghĩa** — mọi số mà CLI/app hiển thị đều có mục trong bảng thuật ngữ (test liệt kê); câu một dòng cho từng mức áp lực
   khớp golden; không câu nào chứa thuật ngữ thiếu giải nghĩa.
5. **Cổng an toàn** — chỉ nhắm vào tiến trình do test sinh, **không bao giờ nhắm vào tiến trình có sẵn của máy**: G1 (dựng chuỗi
   cha–con), G3 (đổi tiến trình giữa lúc hiện và lúc gửi → huỷ), G4, G6.
6. **Docker** — máy chủ HTTP giả trên unix socket: đặt `no` → đọc lại → stop; `update` lỗi thì không stop; không có socket →
   `unavailable`.
7. **Hành vi mới từ hai vòng review** — ánh xạ đầu ra `launchctl print` → `launchd.restarts_after_stop` (`keepalive`,
   `after crash => 1/0`, `successful exit => 0`, không gì, lỗi ở cả hai domain); chuỗi tổ tiên đứt ở tiến trình không đọc được → G1 chặn; kế hoạch dừng tụt về hướng dẫn khi job sẽ bị bật lại (mục 8); `catalog.detached` chặn
   `orphan-quiet`; `procStart` đọc như UTC — test này **chạy với `TZ` khác UTC** (runner CI thường là UTC, sẽ không bắt được lỗi
   đọc nhầm giờ địa phương); đường dẫn `KERN_PROCARGS2` tương đối → `null`.
8. **Hợp đồng JSON** — golden file; kiểm số nguyên byte, thời gian UTC, không có đường dẫn home tuyệt đối, không có biến môi trường.
9. **`hog ports`** — PID, cổng, lệnh, dự án khớp `lps` v0.1.0: đã so trực tiếp trên máy thật (15/15 dòng, 2026-10-26) trước khi xoá
   `legacy/`; nay unit test giữ các luật đặt tên dự án của `lps` (`PortsReportTests`). Cột CWD (`~`) và `[orphan]` (mục 3.4) cố ý khác.
10. **Trên máy thật** (bạn chạy, chụp màn hình gửi lại): CLI < 4 s; app mở menu < 0,5 s với bản quét gần nhất; app ≤ 50 MB; nhận
   ra cửa sổ VS Code sở hữu tsserver; `idle_s` cho từng phiên Claude; watchman không ai đăng ký được đề xuất; docker `unavailable` khi engine
   tắt; cột "Activity Monitor" của bảng thuật ngữ được đối chiếu bằng mắt.

**Xong giai đoạn 1** khi 1–9 xanh trong CI, 10 đạt, bạn duyệt, và đã có skill trong hub (mục 11).

## 11. Cấu trúc repo, cài đặt, skill trong hub

```text
Package.swift                       Swift package, không phụ thuộc ngoài
Sources/HogCore/                    Sensors/ · Model/ · Data/ (catalog, rules, glossary) · Stop/ · Analyzer · Ownership · Reports · Running (Overview) · Presentation
Sources/HogCore/Resources/          catalog/ · rules/ · explain/ (glossary/, headline.json) — đóng gói cùng HogCore
Sources/hog/                        CLI (tự phân tích tham số)
Sources/HogBar/                     app thanh menu (SwiftUI MenuBarExtra), Theme theo design system
Tests/HogCoreTests/                 Swift Testing; Fixtures/ = đầu ra định dạng thật, dữ liệu giả; golden/
Tests/hogTests/                     phân tích tham số của CLI
scripts/                            build-app.sh (dist/Hog.app, LSUIElement, ký ad-hoc) · install.sh
docs/architecture/design-vi.md      tài liệu này · docs/design/ giao diện
```

- Swift 6.2+ (máy có Swift 6.4), **macOS 26 trở lên** (app dùng kính Liquid Glass của hệ thống; nâng từ 14 ngày 2026-10-27, task liquid-glass), arm64. **Không phụ thuộc thư viện ngoài.**
- Build bằng SwiftPM, không có project Xcode để duy trì; `scripts/build-app.sh` tự đóng gói `.app`.
- **Cài đặt giai đoạn 1: build từ nguồn** — `scripts/install.sh` đặt CLI vào `~/.local/bin/hog` và app `Hog.app` vào thư mục Applications của người dùng.
  Build tại máy nên không bị Gatekeeper chặn như app tải về chưa notarize. Phát hành qua Release/tap để sau, khi đã ổn định.
- Tap: khi hog có bản đầu, **gỡ `Formula/lps.rb`** (kèm đoạn formula tự xoá bản `lps` không-brew ở thư mục người dùng — hành vi xoá
  file ngoài quyền của một formula). Nếu sau này phát hành qua tap: dùng file đính kèm Release + `SHA256SUMS`, **không** dùng tarball
  mã nguồn của tag — sha256 của tarball đã đổi hai lần ngày 2026-10-15 (dời tag, đổi tên repo).
- Mã bash `lps`/`install.sh` cũ: giữ ở `legacy/` tới khi `hog ports` khớp (mục 10.9), rồi xoá. README, `CLAUDE.md` của repo và ví dụ
  output (đang chứa tên dự án thật) viết lại cùng giai đoạn 1.
- **Skill trong hub** (`.claude/skills/`, sửa thẳng trên `main` của hub): khi user hỏi "máy nặng vì gì", Claude chạy `hog --json`, đọc
  `headline` + `findings`, trả lời theo thứ tự câu kết luận → ai đang ăn → đề xuất kèm bằng chứng → thứ **đừng đụng** và vì sao, dùng
  đúng lời giải nghĩa trong bảng thuật ngữ. Skill không dừng gì; muốn dừng thì đưa kế hoạch `hog stop` cho user, và chỉ chạy
  `--yes --plan` khi user đồng ý rõ. Giải thích tốt và user đồng ý thì thêm mục vào `Sources/HogCore/Resources/catalog/` qua một task của
  hub (giai đoạn 2, [thiết kế giai đoạn 2](phase-2-vi.md) mục 4); `~/.config/hog/catalog.d/` chỉ để thử nhanh.

## 12. Giai đoạn và điều cần chốt

**Giai đoạn** (dùng thật rồi mới làm tiếp):

1. **Lõi + CLI + app thanh menu tối thiểu + giải nghĩa + skill trong hub** — tài liệu này.
2. ~~Claude trong app: nút "Hỏi Claude" và "Lưu vào danh mục"~~ — đổi ngày 2026-10-26: hog không gọi Claude; người dùng chép thông tin
   đã làm sạch, hỏi Claude ở hub, danh mục khôn dần trong repo; giao diện phong phú hơn. Xem [thiết kế giai đoạn 2](phase-2-vi.md).
3. **Lịch sử**: app đã thường trú nên ghi mẫu RAM theo thời gian (`~/.local/state/hog/`), bắt thứ phình dần, thông báo trước khi máy nặng;
   khi đó "im lâu" đo được thật thay vì thế thay.

**Đã chốt ngày 2026-10-26** (user trả lời từng câu):

| # | Câu hỏi | Chốt |
| --- | --- | --- |
| 1 | Danh mục / quy tắc / giải nghĩa dạng JSON, một file mỗi mục, ghi đè ở `~/.config/hog/`, cấm nhúng lệnh | Đồng ý |
| 2 | Đọc `~/.claude/sessions/<pid>.json` | Có, đọc dung sai |
| 3 | Không bao giờ tự SIGKILL | Đồng ý — G4 |
| 4 | Claude chỉ dừng qua `--yes --plan <plan_id>` sau khi user đồng ý trong chat | Đồng ý |
| 5 | Ngưỡng: phiên Claude rảnh ≥ 2 giờ · `resident_ratio` < 0,1 | Đồng ý, chỉnh sau theo thực tế |
| 6 | Nền tảng | macOS 26+ (từ 2026-10-27; trước đó 14+), Apple Silicon |
| 7 | Ngôn ngữ giao diện, câu kết luận, giải nghĩa | **Việt + Anh** (mục 5), theo ngôn ngữ máy, đổi được |
| 8 | Cài đặt giai đoạn 1 | Build từ nguồn; gỡ `lps.rb` khỏi tap khi hog có bản đầu |
| 9 | Tiến trình hệ thống không đọc được | **Gộp một dòng + nút "Đo chi tiết" chạy `top` một lần** (mục 3.5). Dòng gộp không ghi số ước tính: phép trừ ra số âm — reviewer phát hiện ở mốc chốt 2026-10-26 |
| 10 | App lấy mẫu | Icon mỗi 10 s chỉ đọc mức áp lực; quét đầy khi mở menu |

## 13. Chỗ triển khai khác thiết kế

Ghi khi code giai đoạn 1 (task `hog/phase-1`), theo lời user *"sau khi triển khai xong thì có gì update sau"*.

| Ngày | Chỗ | Thực tế | Vì sao |
| --- | --- | --- | --- |
| 2026-10-26 | Danh mục, mục 7 | Thêm điều kiện khớp `vscode_role`; `container_image: ""` = mọi container | File watcher, pty host, shared process của VS Code có tham số giống hệt nhau (đo trên máy); `"x".contains("")` của Swift là false |
| 2026-10-26 | Fact, mục 6 | Thêm `catalog.id`, `exe.macos` | Quy tắc watchman cần nhận ra mục danh mục; tách "chính macOS" khỏi "công cụ hệ thống user tự chạy" |
| 2026-10-26 | `protect-foreign`, mục 6.2 | Không chặn cứng mọi thứ dưới `/usr/bin`, `/bin` | Chạy thật: chặn luôn `/bin/sleep` do user chạy, tức chặn đúng loại mồ côi cần bắt |
| 2026-10-26 | Cảm biến launchd, mục 3.1 | `launchctl print` chỉ gọi cho ứng viên `may-stop`/`ask`, song song | Gọi cho mọi job lớn tốn 0,3 s (mỗi lần là một tiến trình); không ảnh hưởng kết luận vì fact này chỉ quyết định cách dừng |
| 2026-10-26 | Thời gian, mục 3.1 | Đo bản release trên máy: `hog` ~3 s, `--fast` 0,28–0,30 s | Đạt mục tiêu 4 s và 0,5 s |
| 2026-10-26 | Dữ liệu đi kèm | 22 mục danh mục, 14 quy tắc, 26 mục thuật ngữ | Bảng ở mục 5.2, 6.2, 7 |
| 2026-10-26 | `hog ports`, mục 10 | So với `lps` v0.1.0 trên máy thật: khớp 15/15 dòng (PID, cổng, lệnh, dự án); sau đó xoá `legacy/` (đúng kế hoạch mục 11), test đối chiếu trực tiếp thay bằng unit test các luật đặt tên dự án của `lps` | Bản bash không còn dùng; giữ lại chỉ để chạy test là thứ thừa |
| 2026-10-26 | Câu kết luận, mục 5.1 | Mẫu "có đề xuất" chỉ đếm ("Có N thứ có thể tắt."), không liệt kê | App đã hiện đề xuất thành thẻ ngay dưới; liệt kê làm câu dài gấp đôi (đúng bản mẫu đã duyệt) |
| 2026-10-26 | Snapshot, mục 4 | Thêm `memory.measured_footprint_bytes` | Nền của thanh RAM trong app; là tổng footprint (có thể vượt RAM), không bao giờ đem trừ |
| 2026-10-26 | Cổng dừng, mục 8 (reviewer chốt) | Đích không phải item (tiến trình nhỏ) vẫn được dựng fact + bảo vệ (`Analyzer.item(forPid:)`); không dựng được → G6 chặn | Trước đó tiến trình nhỏ của macOS (vd `cfprefsd`) chỉ cần xác nhận là dừng được |
| 2026-10-26 | Fact, mục 6 | Thêm `launchd.job` (`null` khi cảm biến launchd hỏng) và `self.window` (cùng cửa sổ VS Code với hog) | `exists` biến thiếu số đo thành "không" — trái 6.1; G1 phải gồm "cửa sổ chứa nó" |
| 2026-10-26 | G5 | Không đọc được restart policy → chặn | Dừng mà không hạ policy thì Docker bật lại ngay |
| 2026-10-26 | Snapshot, mục 4 | `--json` gọn mặc định (`--pretty` để đọc); không `--full` thì giữ item có đề xuất + 20 item lớn nhất, process của item có đề xuất + 15 lớn nhất, owner ≥ 50 MB hoặc được tham chiếu | Đo trên máy: 219 KB → 58 KB (mục tiêu ≤ 100 KB) |
| 2026-10-26 | Riêng tư, mục 4 | Che thêm mật khẩu trong URL, `Authorization`/`Bearer`, `-p`/`-a` của client CSDL, tham số query bí mật; thay home chỉ ở ranh giới thư mục | reviewer tìm ra các chuỗi lọt qua cách che theo tên cờ |
| 2026-10-26 | Câu kết luận, mục 5.1 | Thêm mẫu "nghiêm trọng, chưa có gì chắc chắn tắt được" | Trước đó ra câu có danh sách rỗng |
| 2026-10-26 | Lệnh ngoài, mục 3.1/3.2 (qa chốt) | Lệnh chạy trong nhóm tiến trình riêng, hết giờ tắt cả nhóm; `code --status` hết giờ → dọn đúng tiến trình `Code --status` + file `code-stdout-*` hog vừa gây ra, rồi **ngừng gọi tới khi VS Code khởi động lại** (`~/.local/state/hog/vscode-status-timeout`); không có `code --status` thì nhận cửa sổ qua extension host (`--inspect-port=0`), tên theo dự án phổ biến nhất | `code` nhờ LaunchServices (`open -n`) mở `Code --status` không phải con của hog; khi VS Code không trả lời, mỗi lần quét để lại 2 tiến trình mồ côi (qa dọn ~25 cặp) |
| 2026-10-26 | Snapshot, mục 4 | Thêm `--brief` (~21–25 KB: không `processes`, chỉ item có đề xuất, chủ sở hữu lớn; mọi đề xuất `may-stop`/`ask`, tối đa 5 `watch` + 3 `info`) cho Claude | `--json` 58 KB vẫn vượt giới hạn đầu ra của công cụ Bash; qa lần 2: ~19 đề xuất đã chạm 30 000 ký tự |
| 2026-10-26 | Sở hữu, mục 3.4 | Tiến trình mồ côi có `owner.kind = none` dù file thực thi nằm trong `.app` | `python3 -m http.server` (Python.app) bị hạ từ `may-stop` xuống `ask` |
| 2026-10-26 | Fact | `catalog.id`/`catalog.family` = `""` khi không khớp danh mục (không phải `null`) | Khớp danh mục là phép tất định; `null` làm G7 báo "chưa đo" sai |
| 2026-10-26 | App | `Info.plist` có lời giải thích cho quyền Desktop/Documents/Downloads; app quét một lần lúc khởi động | macOS hỏi quyền khi đọc `package.json` trong Desktop; lần mở menu đầu chưa có số |
| 2026-10-26 | `~/.config/hog/config.json` | Đã nạp `commands` (mục 3.1b) | Trước đó chỉ có trong chú thích |
| 2026-10-26 | Giải nghĩa (qa lần 2) | Mọi fact đo được có mục thuật ngữ (`MenuSummary.factGlossary`, test bắt buộc); `hog explain <item>` in `? hog explain <thuật ngữ>` cạnh từng số; fact cấu trúc (tên, đường dẫn) không cần | Trang "Vì sao?" và `hog explain` in số chưa có giải nghĩa (`age_s`, `net.*`, `watchman.subscriptions`…) |
| 2026-10-26 | Lệnh ngoài, mục 3.2 (qa lần 2) | Mỗi luồng đầu ra tối đa 16 MB; vượt thì tắt cả nhóm, mã thoát khác 0. Đầu ra đọc dần vào bộ đệm, nên tiến trình cháu tách nhóm mà giữ pipe không làm mất phần đã đọc | `yes` làm hog đọc 5,9 GB vào RAM |
| 2026-10-26 | Riêng tư, mục 4 (qa lần 2) | Che thêm cờ chứa `passwd`, `pwd`, `pass`, `credential`, `bearer`, `cookie`. Cờ ngắn `-k` **không** che | `-k` của `curl` là cờ không có giá trị; che thì mất tham số kế tiếp. Che thừa (vd `--passthrough x`) chấp nhận được, vì lệch về phía an toàn |
| 2026-10-26 | Sở hữu, mục 3.4 (qa lần 3) | File thực thi chính của app đã cài (`/Applications/X.app/Contents/MacOS/X`, cả trong thư mục Applications của user) không bao giờ là mồ côi; `Python.app` nằm trong framework hoặc trong app khác vẫn có thể | App GUI chạy từ terminal rồi đóng terminal có ppid 1 — trước đó mất chủ sở hữu |
| 2026-10-26 | Lệnh ngoài, mục 3.2 (qa lần 3) | Luồng đọc dùng `poll` và dừng theo lệnh; fd chỉ đóng sau khi luồng đọc đã dừng | Đóng fd khi luồng đọc còn chặn trong `read` thì số fd bị dùng lại có thể làm nó đọc nhầm pipe của lệnh sau |
| 2026-10-26 | Riêng tư, mục 4 (qa lần 3) | Che giá trị header `Cookie:`/`Set-Cookie:` như `Authorization:` | `curl -H "Cookie: sid=…"` lọt |
| 2026-10-27 | CPU và nhiệt (task `cpu-thermal`) | Snapshot có `cpu.thermal` (`nominal`/`fair`/`serious`/`critical`) từ `ProcessInfo.thermalState` — không lệnh ngoài, không quyền admin, đọc cả ở `--fast` và mỗi 10 s cho icon; câu kết luận thêm câu "máy đang nóng" (`serious`/`critical`, nâng mức lên ít nhất `warn`/`critical`) hoặc "CPU đang bận" (CPU cả máy ≥ 80 %), kèm 3 thứ ăn CPU nhiều nhất (theo app, % một nhân); app có dòng "CPU · Nhiệt" và mục "Đang ăn CPU" (khi máy ấm trở lên hoặc CPU ≥ 50 %), icon đổi màu theo mức xấu hơn giữa áp lực và nhiệt; quy tắc `cpu-heavy` (watch: ≥ 80 % một nhân lúc đo và ≥ 10 % trung bình từ lúc chạy); giải nghĩa `thermal-state`, `cpu-machine` | User hỏi *"hog có đo cpu máy nóng gì không?"*. Nhiệt độ bằng độ C và quạt cần `sudo powermetrics` hoặc API riêng của Apple: không làm |
| 2026-10-27 | CPU và nhiệt (reviewer + qa chốt) | `cpu.top` tính từ **mọi** tiến trình của lần quét, trước bước cắt kích thước: app gốc (cộng mọi tiến trình), chương trình không chủ gộp theo tên (`perl (×8)`), và `system` = CPU cả máy đã dùng trừ phần tiến trình đọc được (tiến trình của user khác: WindowServer, kernel_task); `null` ở `--fast`. Tiến trình ≥ 50 % một nhân thành item dù nhỏ. `cpu.avg_pct` chia cho thời gian tới mẫu CPU thứ hai. Câu "nóng" nói "có thể tự giảm tốc" | Danh sách cũ chỉ lấy từ item (bỏ sót tiến trình nhỏ ăn 100 %), bỏ qua tiến trình hệ thống mà không báo; tiến trình 1 s tuổi báo trung bình 197 %; "chưa đo (--fast)" hiện cả khi không chạy `--fast` |
| 2026-10-27 | CPU và nhiệt (reviewer + qa lần 2) | Dòng `system` trừ CPU của chính hog và các lệnh nó chạy (`getrusage` `SELF` + `CHILDREN` trong đúng cửa sổ hai mẫu CPU cả máy); CPU trung bình dùng chung một hàm cho `items[]` và `processes[]`; chương trình không chủ gộp theo tên + dự án | Dòng `system` cao hơn thực ~35 điểm vì gồm cả lượt quét của hog (`lsof`, `launchctl`…); `processes[].cpu.avg_pct` vẫn 203–252 % với tiến trình 1 s tuổi |
| 2026-10-27 | Thứ tự quét (reviewer lần 3) | Cảm biến ngoài (`lsof`, `launchctl`, `code --status`, watchman, Docker) chạy **xong trước**, rồi mới tới khoảng đo CPU 1 s (ticks cả máy + CPU từng tiến trình, hog chỉ ngủ); phần hog còn tốn trong khoảng đó (`getrusage`) vẫn bị trừ khỏi `system`. Đổi lại thời gian quét đầy đủ là *cảm biến + 1 s* thay vì *max(cảm biến, 1 s)*: ~1,3 s khi không có `code --status`, ~2,9 s khi có (reviewer đo, VS Code chạy); nếu `code --status` chậm như lần đo ngày 26 (2,7–2,8 s) thì có thể chạm 4 s — mục tiêu < 4 s của mục 3.1 cần theo dõi. Giới hạn còn lại: tiến trình sống ngắn hơn khoảng đo (vd trình biên dịch khi build) không có ở cả hai mẫu, nên CPU của nó rơi vào `system` | `code --status` mở `Code --status` không phải con của hog: CPU của nó (+ ~200 điểm khi VS Code chạy) bị tính là `system`; lệnh con còn chạy lúc mẫu thứ hai cũng không được `getrusage` đếm |
| 2026-10-27 | Thứ tự quét (reviewer lần 4) | Danh tính tiến trình trong khoảng đo lấy từ hai mẫu của chính khoảng đó: tiến trình mở ra trong lúc chạy cảm biến vẫn được tính là đọc được (không rơi vào `system`); test gọi `Scanner.scan()` thật với lệnh giả (`launchctl` 0,6 s) để khoá thứ tự | Khoảng từ lần đọc đầu tới mẫu thứ hai dài hơn trước |
| 2026-10-27 | Giao diện, mục 9 (task `ui-compact`) | Menu và `hog` làm lại theo hướng "Kết luận trước" (user chọn, duyệt bản 2 + "giống macOS"): trạng thái + vòng RAM đã dùng (như Activity Monitor, `memory.used_bytes`, màu theo áp lực) + 3 số lời thường + "Nên dọn" (chọn nhiều, dọn một lần, mỗi thứ qua cổng) + "Đang chạy" gom theo **dự án** (cửa sổ VS Code lấy dự án đa số tiến trình của nó) + "Tất cả" có tìm; thành phần gốc macOS. `Overview` (HogCore) thay `MenuSummary`; `hog --all`. Bản mẫu và luật: `docs/design/design-system.md`, `docs/design/compact/` | User: *"hog hiển thị quá nhiều thông tin … khi nào action vào thì mới show thông tin ra"*, *"mở hog sẽ biết được cái gì đang chạy (… dự án nào)"*, *"vẫn liệt kê đầy đủ các tiến trình"* |
| 2026-10-27 | Nền tảng + giao diện (task `liquid-glass`) | macOS 26+; app dùng kính Liquid Glass của hệ thống (khối kính kiểu Trung tâm điều khiển). Dòng "Nên dọn" mở trang thứ đó (là gì từ danh mục `Entry.summary`, lệnh đã làm sạch như `hog.share/1`, vì sao, tắt thì sao). "Nên dọn" bỏ finding `ask`/`watch` có `respawns: by-parent`. Câu lý do nói CPU theo % cả máy qua chỗ giữ chỗ dẫn xuất `{cpu.now_machine}`, `{cpu.avg_machine}` (`FactNames.derived`); fact và evidence vẫn % một nhân | User: *"giao diện … có vẻ là macos cũ"*; *"nhấn vào để xem chi tiết nó đang chạy gì thì mới biết để ra quyết định"*; tiến trình GPU của VS Code nằm trong "Nên dọn" dù tắt không được gì; câu "88 % CPU" cạnh số "11 % cả máy" |
| 2026-10-27 | Nhiệt độ + quạt (task `temperature-fans`) | Snapshot có thêm `heat` ở cấp gốc (`chip`, `key_table`, `keys_verified`, `cpu_avg_c`/`cpu_max_c`/`cpu_sensors`, `gpu_*`, `fans: [{index, rpm, min_rpm, max_rpm}]`; `fans: []` = không có quạt, `null` = không đọc được); `cpu.thermal` giữ nguyên. Đọc SMC chỉ đọc, không root, cả ở `--fast` (~3 ms); cảm biến `smc` trong `sensors` (`unavailable` khi chip chưa có bảng). CLI: `nhiệt 53 °C (macOS: mát) · quạt đứng`; app: ô "Nhiệt" là °C trung bình CPU (màu theo `thermalState`), nhãn "Nhiệt · mát", mở giải nghĩa `temperature` kèm chi tiết + nguồn. Giải nghĩa mới `temperature`, `fans` | Hàng "CPU và nhiệt" ở trên ghi độ C cần `sudo powermetrics` — sai: SMC đọc được không cần root (đo 2026-10-27). Ghi rõ "macOS:" vì lúc máy vừa build, CPU 89–95 °C mà macOS vẫn đánh giá "mát" — hai số đo khác nhau, đặt cạnh nhau dễ tưởng mâu thuẫn. Điều khiển quạt cần ghi SMC bằng root → không làm (user chọn) |
| 2026-10-27 | Chữ cạnh số °C (task `temperature-fans`, góp ý khi cài thử) | Chữ cạnh °C là **quạt quay bao nhiêu % sức** (quạt bận nhất, % so với `F<n>Mx` của chính nó; một quạt không đọc được mức tối đa → không nói %), hoặc "quạt đứng"; macOS `serious`/`critical` → chữ của macOS ("nóng"/"rất nóng": "có thể giảm tốc" bị cắt trong ô ~100 pt); máy không quạt → chữ của macOS. CLI: `nhiệt 89 °C · quạt 4154 vòng/phút (67 %)`; nóng trở lên thêm `(nóng, có thể giảm tốc)`. `nominal` đọc là "bình thường"/"normal" (trước: "mát"/"cool"), số °C khi `nominal` không còn màu xanh lá. Giải nghĩa nói rõ trạng thái của macOS là về giảm tốc, không phải độ nóng | User: *"chỗ nhiệt độ bạn xem lại có hợp lý không nhé, mình thấy nó nóng mà báo là mát"*. Đo lúc đó: CPU 89 °C (nóng nhất 94), quạt 3861/4154 vòng/phút (~67 %), `thermalState` `nominal`, `pmset -g therm` không có cảnh báo nhiệt hay giới hạn CPU — máy nóng thật nhưng chưa giảm tốc. User chọn "tốc độ quạt" thay vì giữ chữ của macOS (nói đúng nghĩa) hay ngưỡng °C tự đặt (trái luật đo, không đoán) |
| 2026-10-27 | Cách viết giải thích (task `temperature-fans`, góp ý khi cài thử) | Viết lại toàn bộ `summary`/`stop_effect` (23 mục danh mục), `plain`/`how_to_read`/`act` (30 mục giải nghĩa) và vài `reason` bằng lời thường, mỗi ý một dòng; app hiện thành gạch đầu dòng có tiêu đề, CLI in "• "; lý do của nhiều quy tắc và ghi chú launchd là ý riêng. Xem mục 5.2 › Cách viết | Chủ dự án thấy lời giải thích "hàn lâm kỹ thuật quá", dồn một đoạn khó đọc |
| 2026-10-27 | Nhãn trên từng thứ đang chạy (task `temperature-fans`, góp ý khi cài thử) | `Overview.Entry.safety`: đừng tắt (bảo vệ `hard`) > tắt vô ích (danh mục `respawns: by-parent`) > đang dùng (bảo vệ `soft`) > có thể tắt (gợi ý `may-stop` hog tự dừng được, tức thứ được tick sẵn). Dòng gộp nhiều tiến trình lấy nhãn mạnh nhất; tiến trình hog không phân tích (nhỏ, không trong danh mục) không có nhãn. App: nhãn cạnh RAM; `hog --all`: cột cuối | User: *"những tiến trình con bên trong có thể thêm nhãn để biết cái nào an toàn có thể tắt không nhỉ?"*. "Tắt vô ích" thắng "đang dùng": máy chủ ngôn ngữ của cửa sổ đang mở tắt cũng bật lại ngay, đó là lý do quyết định |
| 2026-10-27 | Trang của một thứ: "Nếu dừng" | Mọi trang có phần "Nếu dừng": nhãn mức độ (`Format.safetyMeaning`) + `stop_effect` của danh mục (hoặc của đề xuất), thứ chưa có trong danh mục ghi "hog chưa biết… nên chưa biết tắt thì ảnh hưởng gì". Trước: chỉ trang có đề xuất mới có "Tắt thì sao" | User (trang cửa sổ VS Code, không có đề xuất): *"nếu lỡ mình dừng thì sao? nên giải thích mức độ của nó nhỉ"* |
| 2026-10-28 | Cổng chốt `temperature-fans` (reviewer + qa) | Bảng `m1-pro` riêng (đo); `m1` (M1/Max/Ultra) chưa kiểm. `jest-worker` `respawns: never`. Nhãn: gợi ý `may-stop` thắng `by-parent` (thứ mồ côi không còn cha bật lại) — hog tự dừng được thì "có thể tắt", chỉ đóng tay (mọi mục `by-parent` là `manual`) thì không nhãn, dòng hiện lý do. `thermalMeaning` chỉ nói điều đã đo (`fair` không nói về giảm tốc; `critical` "có thể giảm tốc mạnh"); giải nghĩa nhiệt độ "thường chỉ". Ô Nhiệt không có °C mở `thermal-state`. Quạt: có quạt không đọc được → không nói "quạt đứng". Danh mục khớp theo ranh giới (`bin/tsc `, `bin/pnpm `, `dispatcher.js dev`): `args_contains` so trên dòng lệnh + một dấu cách, nên lệnh trần (`node …/bin/tsc`) vẫn khớp. `args: null` nói cả lý do quyền | Reviewer: khẳng định chưa kiểm chứng (bảng M1 gộp, jest-worker by-parent, "chỉ khi"), nhãn mâu thuẫn với "Nên dọn", popover sai khi không có °C. QA: "quạt đứng" khi một quạt chưa đọc, khớp nhầm `tsc-alias`/`pnpmfile.js`/`storybook build` |
| 2026-11-04 | Ghi đè cục bộ, mục 6.3 (task `data-override-warnings`) | File dữ liệu không đọc được (quyền, symlink treo, thư mục, FIFO, > 1 MiB) hay thư mục `<loại>.d` không liệt kê được → bỏ qua **kèm cảnh báo** cho cả 4 loại; `headline.json` cục bộ cũng vậy; bảng khoá SMC tối đa 64 khoá mỗi danh sách | QA cổng chốt `temperature-fans`: các file đó bị bỏ im lặng; 20 000 khoá làm mỗi lần quét mất 4,4 s |
| 2026-11-04 | Danh mục `respawns: by-parent`, mục 7 (task `orphan-stop-effect`) | Thứ `by-parent` mà **mồ côi** (cha đã thoát) là chương trình thường: chiến lược `signal`, `respawns: never`, câu "Nếu dừng" của ca mồ côi (đề xuất, trang, `hog explain`); `orphan-quiet` trên nó được tick sẵn, nhãn "có thể tắt". Chưa có đề xuất thì không nhãn "tắt vô ích" và đứng dòng riêng ("mồ côi"), không gộp với bản còn cha cùng tên | Reviewer cổng chốt `temperature-fans`: trang nói "VS Code bật lại ngay" cạnh "thứ đã mở nó đã tắt"; nút "Cách đóng" dẫn "Restart TS Server" khi không còn cửa sổ. User chọn cho hog tự dừng |
| 2026-11-04 | Kế hoạch dừng khi chưa có đề xuất, mục 8 (task `orphan-stop-effect`) | `Stopper.catalog`: chưa có đề xuất thì cách dừng và câu "tắt thì sao" của kế hoạch lấy từ danh mục (`stopping(orphan:)`, như trang) thay vì SIGTERM + "chưa biết"; thứ ngoài danh mục giữ như cũ. `catalog` là tham số bắt buộc của `Stopper` (quên gán thì không build được). `duplicate-language-server` bỏ qua thứ mồ côi | QA: trang nói câu mồ côi, hộp "Dừng…" ngay sau đó nói "chưa biết"; tsserver mồ côi bị gọi là "cũng chạy ở 2 cửa sổ khác". User: làm luôn, không ghi backlog |
| 2026-12-25 | CPU của dự án tính thiếu | Đo trên máy 8 nhân đang chạy build và test: bản trước gán 39–42 % sức máy cho macOS, trong khi tiến trình của hệ thống và nhân chỉ dùng 17–23 %. Mỗi tiến trình trong snapshot có thêm `cpu.finished_pct` (vắng khi không có): phần của các chương trình nó đã mở mà xong trong lúc đo. Tổng theo dự án, app, cửa sổ đều cộng cả hai; luật `cpu-heavy` thì vẫn chỉ xét `now_pct` của chính tiến trình. |
| 2026-12-25 | CPU của hệ thống có tên | "macOS và hệ thống" trước là phần còn lại sau khi trừ, nên không nói được Spotlight hay cửa sổ đang ăn. Snapshot có thêm `cpu.system_pct` (tổng, % một nhân), `cpu.system` (tối đa 8 chương trình từ 1 % trở lên, gộp theo tên) và `cpu.rest_pct` (chưa ai nhận: nhân macOS, chương trình xong trước khi kịp nhìn mà cha của nó hog không đọc được). Ba phần cùng `processes` cộng lại đúng bằng CPU cả máy; `ps` nhìn lệch giờ với hog vài chục mili giây nên phần hệ thống không bao giờ được vượt chỗ còn lại. `cpu.top` giữ nguyên nghĩa cũ. |
| 2026-12-25 | Lệnh ngoài kẹt trong macOS | `Command.run` chờ thêm nhiều nhất 1 giây sau SIGKILL. Trước đó nó chờ tới khi tiến trình biến mất, mà một lệnh đang bị chính macOS giữ (trạng thái `U`) thì có khi cả phút mới chết. Phần thu dọn giao cho một luồng riêng. |
| 2026-12-25 | Menu mới: một chạm và thứ không dọn được (task `ui-redesign`) | Danh mục có `loses_nothing`, `loses`, `keeps` (mục 7). Thư mục dữ liệu mới `Resources/notices/`: thứ ăn nhiều CPU mà không dừng được (Spotlight), kèm lời khuyên và trang System Settings để mở; `settings_url` chỉ nhận `x-apple.systempreferences:`. Orphan dưới 50 MB gộp thành một dòng | Bản vẽ user duyệt: "Dọn" watchman một chạm, dev server thì hỏi và nói rõ mất gì, Spotlight có dòng riêng nói vì sao không dọn được |
| 2026-12-25 | "Nên dọn", mục 6 (task `ui-redesign`) | Fact `tree.established`, `tree.cpu_avg_pct`, `queue.job`; `protect-queue-job`; `orphan-quiet` xét cả cây tiến trình và chỉ cho thứ không ai dùng tiếp được (language server, tiến trình của editor), phần còn lại sang `orphan-tool` và `orphan-unknown` (chỉ hiện); `dormant-large` đòi tuổi và CPU; "Nên dọn" chỉ còn thứ có vẻ không ai cần, chỉ `may-stop` có nút; trước khi dừng thì quét và xét lại (`Stopper.renew`); danh mục khớp theo đoạn đường dẫn, không theo từ trần | Lần đầu mở menu mới trên máy thật, danh sách mời dọn năm thứ đang có người dùng: hai tiến trình của một job đang chạy, một PostgreSQL của bộ test (tự nó dùng 0,02 % CPU, các tiến trình con đã xong 4,84 %), một vòng lặp nền 8 MB, và một tiến trình của macOS mà hog sẽ từ chối dừng. Hai lượt người soát độc lập chỉ thêm: dev server do một phiên bật luôn trông như mồ côi; lệnh nào nhắc tới `tsserver.js` cũng bị nhận là language server; "Buộc tắt" không bao giờ chạy được vì bước quét lại hỏi lại điều đã trả lời |
| 2026-12-25 | "Nên dọn", lượt soát thứ ba | Danh mục có `script_contains` (mục 7); `tree.partner` thấy cả bản sao của đầu kia, FIFO, terminal và thứ đang nghe; `orphan-busy` đòi CPU lúc này; helper của editor ở cwd `/` cũng là mồ côi (mục 3.4); số đo của watchman gắn với PID, đếm cả trigger; `hog stop` trong terminal quét lại sau câu trả lời; cổng hỏi so theo `because`; cảm biến hỏng là `null` | Người soát chạy thật từng đường: nút "Dọn" vẫn tắt được một việc đo của người dùng, một máy chủ đang trả lời editor qua FIFO, và tắt nhầm server watchman này thay cho server kia; ngược lại, language server mồ côi của VS Code mở từ Dock thì chưa bao giờ được thấy |
| 2026-12-25 | Helper mồ côi mà còn người dùng, mục 7 (task `ui-redesign`) | `CatalogEntry.stopping(orphan:)` nhận `OrphanUse` thay cho đúng / sai; `tree.partner` được xem cho mọi helper mồ côi, kể cả thứ không nằm trong snapshot (`Analyzer.item(forPid:)`); còn session bên dưới thì hog không dừng, còn thứ nối vào hoặc không đo được thì G2 hỏi và nói rõ. `Stopper.renew` hỏi lại cách dừng thay vì giữ cách cũ: từ lúc hỏi tới lúc đồng ý mà có người nối vào thì thôi. Số "giữ" và số "thêm được" của một dòng tính trên cùng một nhóm process | Người soát mở một tsserver mồ côi đang trả lời editor, và một extension host có `claude` bên dưới: trang process và `hog stop` đều nói "Không mất gì" và mời dừng. Từ 2026-11-04 đã vậy, chỉ là chưa ai thấy vì helper ở cwd `/` chưa được coi là mồ côi |
| 2026-12-26 | Menu: nhìn là biết bấm được, "Nên tắt" thay "Nên dọn" (task `menu-de-hieu`) | Chủ dự án dùng thật rồi góp ý: *"câu đầu nên nói rõ dọn là dọn cái gì ram hay là gì, nút play chỗ queue mình không biết có nhấn được không, tab đang chạy/queue/nên dọn bấm mà không thấy gì khác lắm"*; chọn mẫu bỏ hẳn tab. Câu đầu gọi tên thứ nên tắt và nói nó **đang giữ** bao nhiêu RAM (không hứa trả lại, mục 6); thứ chỉ để đọc không còn hình nút; hàng chờ dài hiện 3 job đầu. Luật ở [design-system.md](../design/design-system.md#nhìn-là-biết-bấm-được). `hog` trong terminal đổi theo cùng tên. Luật nào vào danh sách thì không đổi. |
| 2027-01-02 | Mồ côi ở chỗ tạm, mục 3.4 và 6.2 | `Ownership.isOrphan` nhận cwd ở chỗ tạm, trừ phần của một app đang mở; `orphan-busy` kích hoạt từ 30 phút khi trung bình ≥ 80 % một nhân; câu của nó nói thêm khả năng bị treo; thứ mồ côi chỉ to hoặc chỉ bận thì từ 30 phút mới vào "Nên tắt" | Một bài thử Swift treo trong `/private/tmp` ăn hơn một nhân suốt 16 giờ. hog chỉ nói "một lý do máy nóng" và tính CPU đó cho Xcode, không nói thứ mở nó đã tắt |
