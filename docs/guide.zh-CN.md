# iPhone Activity Archive 使用与维护手册

这款原生 macOS 应用把一台 iPhone 的前台活动记录长期保存在 Mac 上。日常使用只需正常登录 Mac。想看每天的时长，打开 **iPhone Activity Archive**，点 **Show Archive**，再打开 `daily.csv`。

应用没有联网代码，无需打开聊天软件或保持窗口运行。macOS 负责定时启动它。要做长期分析，请优先读本机正在更新的归档，聊天里以前下载的 CSV 只代表当时的快照。

## 第一次安装公开版

在装有 Apple Command Line Tools 或 Xcode 的 macOS 15 及以上系统中，进入仓库目录，依次执行 `./test.sh` 和 `./build.sh`。测试只使用合成数据。把 `.build` 中生成的应用移动到个人的 `~/Applications` 目录，检查源码后再给这个应用「完全磁盘访问权限」。这个权限范围很广。授权后从 Finder 打开应用，首次成功导入后才会安装定时任务。完整构建与停用方法见 [README](../README.md)。

公开版首次需要识别出唯一符合条件的 iPhone。若有多台候选设备，在首次成功导入前，可在归档目录的 `preferred-model.txt` 中只填一行硬件型号标识。若相同型号仍对应多台设备，程序会停止，不会代替你选。绑定成功后修改这个文件不会改变已归档的设备。

## 交给下一次聊天

可以直接把下面这段话和这份手册交给有本机文件访问能力的助手。最后一行换成你的具体问题即可。

> 请根据这份手册，在当前 Mac 的 `~/Library/Application Support/iPhoneActivityArchive/` 目录只读分析这台 iPhone 的活动。先读 status.txt，核对最近运行时间与最新事件时间，再读 daily.csv。需要逐 App 或逐时段分析时，以只读方式打开 archive.sqlite，优先查询 sessions 和 daily。不合并其他设备，不开启跨设备共享，不修改数据库、权限或定时任务。未经我明确同意，不要把原始记录、应用列表、设备标识或日志上传到任何服务。按 America/Los_Angeles 自然日统计，单独标注今天、首末日、空白日期、未配对事件和可能延迟的记录。回答时说明实际数据范围、计算方式与局限。
>
> 我的任务是分析最近四个已结束的自然周，比较工作日和周末的日均前台使用时间，并指出哪些日期值得核对。

如果助手不能访问这台 Mac，可以按需提供只含每日汇总的 CSV。无需为了查看日总量共享完整数据库。

## 1. 文件在哪里

在 Finder 中按 **Command + Shift + G**，粘贴以下路径。波浪号表示当前 macOS 用户的主目录。

```text
~/Library/Application Support/iPhoneActivityArchive/
```

| 文件 | 用途 |
| --- | --- |
| `daily.csv` | 每日汇总。适合直接用 Numbers、Excel 或脚本查看。每次成功导入后重写，请另存自己的批注。 |
| `archive.sqlite` | 主数据库，保存原始记录、使用区间、每日合计、设备绑定和导入历史。 |
| `backup.sqlite` | 每个太平洋自然日首次成功备份时刷新的一份滚动快照。只保留最近一份，与主库在同一块磁盘。 |
| `status.txt` | 最近一次检查的时间、事件范围、计数、警告或错误。 |
| `schedule.txt` | 上次手动启动时的定时任务登记结果。要确认任务现在是否已加载，请用下面的检查命令。 |
| `.lock` | 防止两次导入同时写入数据库的锁文件。平时不需要操作。 |

程序通常位于 `~/Applications/iPhone Activity Archive.app`。定时配置在 `~/Library/LaunchAgents/` 目录下，文件名由程序的 Bundle ID 加 `.hourly.plist` 组成。下文的命令会从本机安装包中读取实际 ID，避免不同版本的名称差异。

## 2. 记录与归档怎样衔接

1. 苹果系统先在 Mac 上留下来自手机的底层活动记录。应用没有直接读取手机、强制 iCloud 同步或改变系统共享设置的功能。
2. 应用用设备元数据识别 iPhone，再绑定一个具体设备。之后只读这个设备的远端记录目录。遇到设备消失或冲突时会停止导入，保留已有记录。换手机时不要直接清空绑定表。
3. 每次运行都会重新扫描可用记录。通过完整性校验的活动原始字节会写入 SQLite。重复读取相同记录不会重复增加时长，较晚到达的事件可以补齐旧日期。
4. 应用按 App 配对进入和离开前台的事件，生成使用区间和每日汇总。无需后台一直驻留。

| Mac 状态 | 预期行为 |
| --- | --- |
| 已登录且处于唤醒状态 | 每小时的第 17 分钟触发一次。运行完即退出。 |
| 合盖或睡眠 | 睡眠期间暂停。唤醒后，错过的定时触发合并补跑。 |
| 已关机或账户已退出 | 不运行。重启后需要登录这个 macOS 账户，用户级任务才会加载并运行一次。 |
| 关闭应用窗口或聊天软件 | 不影响已注册的定时任务。 |

自动补录取决于苹果系统仍保留哪些记录。长时间关机、手机或系统升级、设备重新配对、同步延迟都可能导致空缺。即使后台任务成功，手机最新的数据也可能尚未到达 Mac。应用只保存能够读到的记录，不能保证逐项覆盖苹果设置中的网站、通知或拿起次数。

## 3. 怎样核对数字

**日期与时间。** 每天按 `America/Los_Angeles` 的本地午夜分界，自动处理夏令时。旅行时仍采用这一时区。与手机对比时，要确认手机选中同一台设备、同一个日期，并考虑手机当时的时区。

**时长。** 只用 `App.InFocus` 中的普通 App 前台事件计算。进入、离开同一个 App 算一段。跨午夜切成两天，多个区间重叠的时间只计一次。系统浮层事件保留在原始表里，日总时长不包含它们。无法配对、时长非正或超过 24 小时的区间不补猜时长。前台时长与屏幕点亮时间、苹果界面的屏幕使用时间可能有差异。

| CSV 字段 | 含义 |
| --- | --- |
| `date_pacific` | 太平洋日期，格式为 YYYY-MM-DD。 |
| `foreground_hh_mm_ss` | 用于阅读的时分秒，四舍五入到秒。 |
| `foreground_seconds` | 保留小数的前台秒数。计算平均、合计时使用这一列。 |
| `overlap_removed_seconds` | 避免重复计时而扣掉的重叠秒数。 |
| `paired_starts` | 这一天开始的已配对区间数。跨日区间只在起始日计一次。 |
| `unpaired_events` | 未计入时长的未配对或无效事件数。 |
| `coverage` | `in_progress` 为今天，`first_observed` 和 `last_observed` 为记录边界，`observed` 表示有数据，`no_paired_data` 表示没有可计算区间。 |

**空白不等于零。** 计算完整日平均值时排除当天，核查首末日和缺失日，注明实际纳入了多少天。有事件也不能证明全天覆盖完整。

## 4. 检查运行是否正常

以下命令只读取状态，适用于 macOS 自带的终端。查看状态通常无需给终端额外的完全磁盘访问权限。不要把包含个人路径的完整终端输出公开。

```sh
app="$HOME/Applications/iPhone Activity Archive.app"
base="$HOME/Library/Application Support/iPhoneActivityArchive"
job="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist").hourly"
cat "$base/status.txt"
printf '\n'
launchctl print "gui/$(id -u)/$job" | grep -E 'program =|state =|runs =|last exit code|Minute'
```

- `state = not running` 通常只是任务在等待下次触发。先看 `last exit code = 0`，再看最近一次运行和最新事件时间。
- `Last check` 是程序检查的时间。`Range` 右端是最近一条手机 App 事件的时间。后者可能较早。
- `Newly stored: 0` 表示这次没有新增记录。连续多次为零时还要核对手机是否有新的实际使用。
- 超过 36 小时没有新事件，程序会在 `status.txt` 中写入警告。它不会主动发消息。如果任务根本没有启动，状态文件本身也会过期。
- 如需手动补跑，退出再重新打开应用，或在确认任务已加载后单独运行以下命令。这一步会写入新记录。

```sh
app="$HOME/Applications/iPhone Activity Archive.app"
job="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist").hourly"
launchctl kickstart "gui/$(id -u)/$job"
```

## 5. 给数据分析者的只读查询

SQLite 中所有以 `_cf` 结尾的时间字段，单位都是从 2001-01-01 00:00:00 UTC 开始的秒数。转换为 Unix 时间时加 978307200。用原始浮点数计算时间差，最后一步再做显示舍入。按本工具的日期分组时，使用明确的太平洋时区。

| 表或视图 | 推荐用途 |
| --- | --- |
| `daily` | 直接读 `foreground_s` 得到每日去重秒数。`sum_s` 是去重前的总和。`overlap_s` 是两者之差。 |
| `sessions` | 每个已配对区间的 `start_cf`、`end_cf` 和 `bundle`。逐小时或逐日拆分时要裁剪跨边界区间。 |
| `app_events` | 已去重的前台变化事件。`in_focus` 为 1 表示进入，为 0 表示离开。 |
| `raw_events` | 原始二进制负载、文件头、记录头、索引条目和来源位置。`time_cf` 是事件时间，`recorded_cf` 是索引时间，`saved_cf` 是归档时间。重算时使用事件时间。 |
| `runs` | 已提交的导入记录。核对 `mode`、`run_cf`、`latest_cf`、`added`、`invalid`、`unparsed`。失败情况也要查看状态文件。 |
| `phone` | 设备绑定，只应有一行。里面有设备标识，正常分析不用读取。 |

**查看最近 14 个有记录的日期。** 结果可能包括当天，缺失日期需对照 CSV 检查。

```sh
db="$HOME/Library/Application Support/iPhoneActivityArchive/archive.sqlite"
sqlite3 -readonly -header -column "$db" '
  SELECT day, round(foreground_s / 60.0, 1) AS minutes, starts, unmatched
  FROM daily ORDER BY day DESC LIMIT 14;'
```

**查看完整归档期间各 App 的前台时长。** 输出会包含应用标识，适合在本机分析。应用间可能重叠，不要把各行简单相加当作每日去重总时长。

```sh
db="$HOME/Library/Application Support/iPhoneActivityArchive/archive.sqlite"
sqlite3 -readonly -header -column "$db" '
  SELECT bundle, count(*) AS intervals,
         round(sum(end_cf - start_cf) / 3600.0, 2) AS hours
  FROM sessions GROUP BY bundle ORDER BY hours DESC LIMIT 20;'
```

**用 Python 查看最近一条导入记录对应的事件时间。** 使用 Python 3.9 或更高版本的标准库。

```python
from contextlib import closing
from datetime import datetime
from pathlib import Path
import sqlite3
from zoneinfo import ZoneInfo

db = Path.home() / "Library/Application Support/iPhoneActivityArchive/archive.sqlite"
tz = ZoneInfo("America/Los_Angeles")
with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as conn:
    row = conn.execute(
        "SELECT run_cf, latest_cf, added FROM runs ORDER BY id DESC LIMIT 1"
    ).fetchone()
    if row:
        checked, latest, added = row
        print("检查时间", datetime.fromtimestamp(checked + 978307200, tz))
        if latest is not None:
            print("最新事件", datetime.fromtimestamp(latest + 978307200, tz))
        print("新增记录", added)
```

## 6. 维护与恢复

- **任务未加载。** 确认应用仍在原路径，手动重新打开一次。查看「系统设置 → 通用 → 登录项与扩展」中的后台运行权限。若出现路径冲突，先检查旧任务指向哪里，不要同时启动两个版本。
- **无法读取苹果数据。** 检查「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中对应的应用。重新编译或替换后签名可能变化，需要重新授权。不要只为排查而打开屏幕使用时间的跨设备共享。
- **更换手机。** 先备份旧库。新设备需要单独确认身份和归档边界。不要把新旧设备强行写到同一个绑定下。
- **备份。** 应用每天只轮换一份同盘快照，无法抵御整机丢失或磁盘损坏。需要长期保障时，用 Time Machine 或另一块受保护的磁盘做独立备份。不要把数据库提交到源码仓库。
- **恢复。** 先停止自动任务并退出应用，另存当前数据库。对候选快照执行只读完整性检查，确认日期范围和设备后再决定是否恢复。不要直接覆盖唯一原件。
- **隐私。** 原始负载可能包含应用标识、使用时刻等私密信息。归档依赖本机账户的文件权限，没有另加数据库密码。公开求助时只描述错误类型，不贴原始负载或完整日志。

以下命令只检查最近的本地备份，返回 `ok` 表示 SQLite 结构通过检查，不能证明每一天都完整。

```sh
sqlite3 -readonly "$HOME/Library/Application Support/iPhoneActivityArchive/backup.sqlite" 'PRAGMA quick_check;'
```
