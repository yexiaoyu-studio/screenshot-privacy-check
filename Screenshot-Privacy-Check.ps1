# 发截图前 · V2.3  /  Windows PowerShell 5.1 · Windows.Media.Ocr
# OCR text and custom words only live in the running process.
param([switch]$SelfTest, [switch]$UiTest)
if ($SelfTest -or $UiTest) { [Console]::OutputEncoding=[Text.Encoding]::UTF8 }
$levels = @('可保留','建议遮挡','必须遮挡')

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing,System.Runtime.WindowsRuntime
[void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
[void][Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
[void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation' + [char]96 + '1'
} | Select-Object -First 1
function Await-OcrOperation($Operation, [type]$Type) {
    $task = $asTask.MakeGenericMethod($Type).Invoke($null, @($Operation))
    $task.GetAwaiter().GetResult()
}
function Read-Pixels($Path) {
    Assert-LocalPath $Path
    if ([IO.Path]::GetExtension($Path) -eq '.webp') {
        # Use the already installed Windows Imaging Component, without downloads.
        $stream=[IO.File]::OpenRead($Path)
        $memory=[IO.MemoryStream]::new()
        try {
            Add-Type -AssemblyName PresentationCore
            $decoder=[Windows.Media.Imaging.BitmapDecoder]::Create($stream,[Windows.Media.Imaging.BitmapCreateOptions]::IgnoreColorProfile,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
            $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add($decoder.Frames[0]); $encoder.Save($memory); $memory.Position=0
            $img=[Drawing.Image]::FromStream($memory)
            try {
                $copy=[Drawing.Bitmap]::new($img.Width,$img.Height)
                $g=[Drawing.Graphics]::FromImage($copy)
                try { $g.Clear([Drawing.Color]::White); $g.DrawImageUnscaled($img,0,0) } finally { $g.Dispose() }
                return $copy
            } finally { $img.Dispose() }
        } catch { throw '无法解码此 WebP。请确认系统已支持该格式，或先在本机另存为 PNG。' }
        finally { $memory.Dispose(); $stream.Dispose() }
    }
    $original = [Drawing.Image]::FromFile($Path)
    try {
        $copy = [Drawing.Bitmap]::new($original.Width, $original.Height)
        $graphics = [Drawing.Graphics]::FromImage($copy)
        try { $graphics.Clear([Drawing.Color]::White); $graphics.DrawImageUnscaled($original,0,0) } finally { $graphics.Dispose() }
        $copy
    } finally { $original.Dispose() }
}

$tones = @([Drawing.Color]::FromArgb(56,94,104),[Drawing.Color]::FromArgb(146,81,6),[Drawing.Color]::FromArgb(174,42,34))

# Priority is rule-specific, not based on a file extension or a confidence score.
# Public / Team assume public posting and sharing with an intended colleague respectively.
function Rule($Kind,$Public,$Team,$Why,$Pattern,$TeamWhy='') {
    [pscustomobject]@{Kind=$Kind;Public=$Public;Team=$Team;Reason=$Why;Other=$TeamWhy
        Rx=[regex]::new($Pattern,([Text.RegularExpressions.RegexOptions]'IgnoreCase,CultureInvariant'),[TimeSpan]::FromMilliseconds(350))}
}
$rules = @(
    Rule '客户／项目线索' 1 0 '建议遮挡或确认是否获准公开。' '(?:客\s*户(?:\s*名\s*称)?|client)\s*[:=：]\s*[\w.-]+(?:\s*[-·|/]\s*[\w.-]+)*' '仅限有权参与该项目的同事。'
    Rule '邮箱' 2 1 '邮箱可直接联系或定位个人，公开前应遮挡。' '[\p{L}\p{N}._%+-]+\s*@\s*[a-z0-9.-]+\s*\.\s*[a-z]{2,}(?![a-z])' '同事是否确实需要这个地址？无关就遮掉。'
    Rule '账号' 2 1 '账号或学工号可能关联到具体个人。' '(?<![\w.])@[\w.-]+|(?:用\s*户\s*名|登\s*录\s*名|账\s*[号户]|帐\s*号|学\s*工\s*号|工\s*号|学\s*号|手\s*机\s*号|username|user(?:\s?id)?|account(?:\s?id)?|login|handle|uid|id|qq|wechat|weixin)\s*[:：=]\s*(?<value>[\p{IsCJKUnifiedIdeographs}](?:\s*(?!(?:项\s*目|部\s*门|学\s*校|电\s*话|邮\s*箱|编\s*号|标\s*签|姓\s*名)\s*[:：=])[\p{IsCJKUnifiedIdeographs}])*|[^\s,，;；]+)' '内部标识可能关联具体个人，仅按协作需要保留。'
    Rule '手机号' 2 2 '号码可直接联系个人，也可能关联其他账户。' '(?<!\d)(?:\+?86[ -]?)?1[3-9]\d[ -]?\d{4}[ -]?\d{4}(?!\d)'
    Rule '疑似证件号' 2 2 '符合证件号码格式，可能直接暴露身份。' '(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dX](?!\d)'
    Rule '访问凭据' 2 2 '可能用于登录或访问服务；不要通过截图分享。' '(?:api[ _-]?key|access[ _-]?token|session[ _-]?id|secret|password|token|密\s*码|验\s*证\s*码)\s*[:：=]\s*[^\s,，;；]+|(?:bearer\s+|sk[-_]|gh[pousr]_)[\w.+/=-]{8,}'
    Rule '路径' 1 0 '可能暴露磁盘结构或项目目录，不反映文件内容。' '(?:[a-z]\s*[:：]\s*[\\/]|\\\\|(?<![\w:/])/(?:[\w.~%-]+/)+)[\w.~/\\%()\[\]-]+(?:[ ]+[\w.~-]+(?=[\\/\.]))*[\w.~/\\%()\[\]-]*' '普通目录在协作中通常可保留，留意客户名和用户名。'
    Rule '本机地址' 0 0 '回环地址只指向本机；另看端口后的路径和参数。' '(?<![\w.])(?:localhost|127(?:\.\d{1,3}){3}|\[?::1\]?)(?::\d{1,5})?(?![\w.])'
    Rule '内网地址' 2 1 '会暴露内网网段或服务端口，公开前应遮挡。' '(?<![\w.])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))(?:\.\d{1,3}){2}(?::\d{1,5})?(?![\w.])' '仅向需要排查该服务的同事展示内网地址。'
    Rule '文件名' 0 0 '仅识别到文件名；另看未配置的客户名和项目名。' '[\p{L}\p{N}_@+().-]+\s*\.\s*(?:png|jpe?g|gif|webp|bmp|tiff?|heic|pdf|docx?|xlsx?|pptx?|csv|tsv|txt|md|zip|rar|7z|json|ya?ml|psd|fig|svg|mp[34]|mov|wav|safetensors|ckpt|gguf|pt|pth|bin|onnx|py|js|ts|html?|css|exe|dll|log|ini|conf|sql|ps1|bat)(?![\w])'
    Rule '模型名' 0 0 '常规模型名不代表私密内容，仍需核对旁边的标签。' '(?:\b(?:sdxl|qwen|llama|flux|gemma)[a-z0-9_.-]*|[\p{L}\p{N}_+().-]+\s*\.\s*(?:safetensors|ckpt|gguf|onnx))(?![\w])'
    Rule '保密标记' 2 2 '名称含有保密提示，遮掉扩展名仍会暴露项目性质。' '(?<![a-z])(?:s[\s._-]*e[\s._-]*c[\s._-]*r[\s._-]*e[\s._-]*t|confidential|top[\s._-]*secret)(?![a-z])'
    Rule '敏感标签' 2 2 '标签可能透露私密内容，即使已遮掉扩展名也可辨认。' '(?<![a-z0-9])(?:r[._ -]?18|18\s*\+|porn|hentai)(?![a-z0-9])'
    Rule '内容线索' 1 1 '标签可能透露私人主题或偏好；确认是否与分享目的相关。' '(?<![a-z])(?:adult|explicit|fetish|lingerie|uncensored|body[\s._-]*swap|thigh[\s._-]*gap|pantyhose)(?![a-z])'
)
# Match tags and literal user keywords even if OCR splits characters or suffixes were masked.
function New-Markers([string[]]$Keywords) {
    $defs = @(
        @('敏感标签',2,2,'标记会透露私密内容的主题，即使只剩名称前半段。',@('nsfw','r18plus','色情','成人内容','裸露','限制级')),
        @('内部信息',2,1,'可能泄露客户或内部业务信息，请核对接收人权限。',@('clientinternal','internalonly','notforrelease','私有项目','客户内部','内部资料','内部专用','仅供内部','未公开','请勿外传')),
        @('保密标记',2,2,'内容带保密提示，分享前要确认是否允许外发。',@('涉密','机密','绝密','禁止外传','保密文件'))
    )
    foreach ($def in $defs) {
        foreach ($term in $def[4]) {
            [pscustomobject]@{Needle=$term;Kind=$def[0];Public=$def[1];Team=$def[2];Reason=$def[3]}
        }
    }
    $seen = @{}
    foreach ($keyword in $Keywords) {
        if (!$keyword) { continue }
        $n = $keyword.Normalize([Text.NormalizationForm]::FormKC) -replace '[\s\p{P}\p{S}\p{Cf}]',''
        if (!$n -or $seen.ContainsKey($n)) { continue }
        $seen[$n]=$true
        [pscustomobject]@{Needle=$n;Kind='自定义词';Public=2;Team=2;Reason='与本次指定的敏感词相符，已忽略大小写、空格和分隔符。'}
    }
}
function Find-Candidates([string]$Text,$Markers,[bool]$Team) {
    foreach ($r in $rules) {
        foreach ($m in $r.Rx.Matches($Text)) {
            $g = if ($m.Groups['value'].Success) { $m.Groups['value'] } else { $m }
            $level = if ($Team) { $r.Team } else { $r.Public }
            $why = if ($Team -and $r.Other) { $r.Other } else { $r.Reason }
            $kind = $r.Kind
            if ($kind -eq '路径' -and ($g.Value -replace '\s','') -match '[\\/](?:Users|home|用户)[\\/][^\\/]+') {
                $kind='用户目录'
                $level=if ($Team) {1} else {2}
                $why='路径含系统用户名，可能把设备或工作内容关联到个人。'
            }
            if ($kind -eq '文件名' -and $g.Value -match '\.\s*(safetensors|ckpt|gguf|onnx)$') { continue }
            [pscustomobject]@{Kind=$kind;Level=$level;Reason=$why;Text=$g.Value;Start=$g.Index;End=$g.Index+$g.Length}
        }
    }
    # NFKC is applied per token before constructing the positions, so indices stay aligned.
    $clean = $Text -replace '[\s\p{P}\p{S}\p{Cf}]',''
    $indexMap=$null
    foreach ($marker in $Markers) {
        $start=0
        while (($pos=$clean.IndexOf($marker.Needle,$start,[StringComparison]::OrdinalIgnoreCase)) -ge 0) {
            if ($null -eq $indexMap) { $indexMap = @([regex]::Matches($Text,'[^\s\p{P}\p{S}\p{Cf}]') | ForEach-Object Index) }
            $start=$pos+$marker.Needle.Length
            $a=$indexMap[$pos]
            $b=$indexMap[$start-1]+1
            $level=if ($Team) {$marker.Team} else {$marker.Public}
            [pscustomobject]@{Kind=$marker.Kind;Level=$level;Reason=$marker.Reason;Text=$Text.Substring($a,($b-$a));Start=$a;End=$b}
        }
    }
}
function Find-TextInLanguage($Bitmap, $Language, $Markers,[bool]$Team,$Stats,[double]$Zoom) {
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($Language)
    if (!$engine) { throw '当前 OCR 语言不可用。' }
    $limit = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    $scale = [Math]::Min($Zoom, $limit / [double][Math]::Max($Bitmap.Width,$Bitmap.Height))
    $scaled = [Drawing.Bitmap]::new($Bitmap, [Math]::Max(1,[int]($Bitmap.Width*$scale)), [Math]::Max(1,[int]($Bitmap.Height*$scale)))
    $memory = [IO.MemoryStream]::new()
    try {
        $scaled.Save($memory,[Drawing.Imaging.ImageFormat]::Png)
        $memory.Position = 0
        $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($memory)
        try {
            $decoder = Await-OcrOperation ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $software = Await-OcrOperation ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
            try { $result = Await-OcrOperation ($engine.RecognizeAsync($software)) ([Windows.Media.Ocr.OcrResult]) }
            finally { $software.Dispose() }
        } finally { $stream.Dispose() }
        $sx = $Bitmap.Width / [double]$scaled.Width
        $sy = $Bitmap.Height / [double]$scaled.Height
    } finally { $memory.Dispose(); $scaled.Dispose() }


    $Stats.Lines=[Math]::Max([int]$Stats.Lines,[int]@($result.Lines).Count)
    $rows = @(foreach ($line in $result.Lines) {
        $joined = ''
        $lastBox = $null
        $words = @(foreach ($word in $line.Words) {
            $b=$word.BoundingRect
            $token=$word.Text.Normalize([Text.NormalizationForm]::FormKC)
            # Keep word offsets, including OCR punctuation splits within a URL.
            if ($joined -and ($b.X-($lastBox.X+$lastBox.Width) -gt 0.27*$b.Height -or
                ($joined -notmatch 'https?[:/]' -and $joined -notmatch 'https?$' -and
                 $token -notmatch '^[\u3400-\u9fff:：/?&=#.-]' -and $joined -notmatch '[:/?&=#.-]$'))) { $joined += ' ' }
            $start=$joined.Length
            $joined+=$token
            $lastBox=$b
            [pscustomobject]@{Start=$start;End=$joined.Length;Box=$b}
        })
        if ($words.Count) {
            $row=[pscustomobject]@{Text=$joined;Words=$words;Rect=$null}
            $row.Rect=Get-SpanBox $row 0 $joined.Length $Bitmap $sx $sy 0
            $row
        }
    })
    Find-Rows $rows $Bitmap $Markers $Team $sx $sy $Stats
}
function Get-SpanBox($Row,$Start,$End,$Bitmap,$sx,$sy,$Pad=4) {
    $boxes=@($Row.Words | Where-Object { $_.Start -lt $End -and $_.End -gt $Start } | ForEach-Object Box)
    $left=($boxes | Measure-Object X -Minimum).Minimum
    $top=($boxes | Measure-Object Y -Minimum).Minimum
    $right=($boxes | ForEach-Object { $_.X+$_.Width } | Measure-Object -Maximum).Maximum
    $bottom=($boxes | ForEach-Object { $_.Y+$_.Height } | Measure-Object -Maximum).Maximum
    [Drawing.Rectangle]::FromLTRB(
        [Math]::Max(0,[Math]::Floor($left*$sx)-$Pad), [Math]::Max(0,[Math]::Floor($top*$sy)-$Pad),
        [Math]::Min($Bitmap.Width,[Math]::Ceiling($right*$sx)+$Pad), [Math]::Min($Bitmap.Height,[Math]::Ceiling($bottom*$sy)+$Pad))
}
function Get-Parts($Item) {
    $Item.Rect
    if ($Item.PSObject.Properties['Tails']) { $Item.Tails }
}
# Source-pixel checks only. A colon inside a message is not enough.
function Find-QuoteBar($Bitmap,$Box) {
    $h=$Box.Height
    if ($h -lt 8 -or $Box.Left -lt 6 -or $Box.Bottom -gt $Bitmap.Height) {return}
    $flank=[Math]::Max(3,[int]($h*0.26))
    $left=[Math]::Max($flank,$Box.Left-[int](1.6*$h))
    for ($x=$Box.Left-$flank; $x -ge $left; $x--) {
        $ok=$true
        foreach ($t in @(0.09,0.28,0.50,0.72,0.91)) {
            $y=$Box.Top+[int][Math]::Floor($t*$h)
            $bg=$Bitmap.GetPixel(($x-$flank),$y).G
            $d=[Math]::Abs([int]$Bitmap.GetPixel($x,$y).G-$bg)
            if ($d -lt 9 -or $d -gt 130 -or [Math]::Abs([int]$Bitmap.GetPixel(($x+$flank),$y).G-$bg) -gt 9) {
                $ok=$false; break
            }
        }
        if ($ok) {return $x}
    }
}

# Search for two isolated dots near the OCR colon. Keep the punctuation
# and quoted body intact even when the engine emits a single word box.
function Get-QuotePrefix($Bitmap,$Row,$Bar,$sx,$sy) {
    $match=[regex]::Match($Row.Text,'^([^:：\r\n]{1,26})[:：](?=\s*\S)')
    if (!$match.Success) {return}
    $pos=$match.Groups[1].Length
    $token=$Row.Words | Where-Object { $_.Start -le $pos -and $_.End -gt $pos } | Select-Object -First 1
    if (!$token) {return}
    $b=$Row.Rect
    $h=$b.Height
    $estimate=$sx*($token.Box.X+$token.Box.Width*($pos-$token.Start+0.5)/($token.End-$token.Start))
    $l=[Math]::Max($b.Left+1,[int]($estimate-0.84*$h))
    $r=[Math]::Min($b.Right-1,[int]($estimate+0.84*$h))
    $bg=$Bitmap.GetPixel(($Bar+[int][Math]::Max(3,0.27*$h)),[int]($b.Top+$h/2)).G
    $run=$l
    $best=$null
    $distance=$h
    for ($x=$l;$x -le $r;$x++) {
        $ink=$false
        for ($y=$b.Top;$y -lt $b.Bottom;$y++) {
            if ([Math]::Abs([int]$Bitmap.GetPixel($x,$y).G-$bg) -gt 14) {$ink=$true;break}
        }
        if ($ink) {continue}
        if ($run -gt $l -and $x-$run -ge 1 -and $x-$run -le 0.28*$h) {
            $mid=[int][Math]::Floor(($run+$x-1)/2)
            $dots=0; $on=$false; $first=0; $last=0; $pixels=0
            for ($y=$b.Top;$y -lt $b.Bottom;$y++) {
                $dark=[Math]::Abs([int]$Bitmap.GetPixel($mid,$y).G-$bg) -gt 14
                if ($dark) {
                    if (!$on) {$dots++}
                    if (!$pixels) {$first=$y}
                    $last=$y; $pixels++
                }
                $on=$dark
            }
            $delta=[Math]::Abs($mid-$estimate)
            if ($dots -eq 2 -and $pixels -le 0.52*$h -and $last-$first -ge 0.31*$h -and $delta -lt $distance) {
                $best=$run; $distance=$delta
            }
        }
        $run=$x+1
    }
    if ($null -eq $best -or $best -le $Bar+0.45*$h) {return}
    [Drawing.Rectangle]::FromLTRB(($Bar+1),[Math]::Max(0,$b.Top-3),$best,[Math]::Min($Bitmap.Height,$b.Bottom+3))
}

function Find-ChatContext($Rows,$Bitmap,$Team,$sx,$sy,$Stats) {
    $level=if ($Team) {0} else {1}
    $anchors=@($Rows | Where-Object { ($_.Text -replace '\s','') -match '撤回了一条消息|^群成员[·•()（）\d]*$' })
    $dialogs=@()
    $hint=$false
    $prior=$null
    foreach ($row in $Rows) {
        $b=$row.Rect
        $h=$b.Height
        if ($h -lt 8 -or $b.Bottom -ge $Bitmap.Height) {continue}
        # A short pale stroke to the left of a line immediately under a message.
        if ($prior -and $b.Top-$prior.Bottom -ge -0.25*$h -and $b.Top-$prior.Bottom -lt 2.6*$h -and
            [Math]::Abs($b.Left-$prior.Left) -le 2.4*$h -and $b.Width -gt 2*$h) {
            $bar=Find-QuoteBar $Bitmap $b
            if ($null -ne $bar) {
                $hint=$true
                $rect=Get-QuotePrefix $Bitmap $row $bar $sx $sy
                if ($rect) {
                    [pscustomobject]@{Kind='引用署名';Level=$level;Reason='根据左侧竖线与冒号定位，请核对引文开头。';Text='引用行署名';Rect=$rect;Mask=$false}
                } else { $Stats.QuoteCheck=$true }
            }
        }
        $prior=$b
        # Avatar beside a contrasting bubble, with a gap between them.
        foreach ($side in @(-1,1)) {
            $edge=if ($side -lt 0) {$b.Left} else {$b.Right}
            $x=[int]($edge+$side*$h*2.6)
            $y=[int]($b.Top+$h*0.5)
            if ($x -le 0 -or $x -ge $Bitmap.Width -or $b.Bottom+$h -ge $Bitmap.Height) {continue}
            $gap=$Bitmap.GetPixel([int]($edge+$side*1.26*$h),$y).G
            $fill=$Bitmap.GetPixel([int]($edge+$side*0.22*$h),$y).G
            $avatar=$Bitmap.GetPixel($x,$y).G
            if ([Math]::Abs([int]$gap-$fill) -gt 8 -and [Math]::Abs([int]$gap-$avatar) -gt 18) {
                $dialogs+=$b; break
            }
        }
    }
    $title=$Rows | Where-Object {
        $_.Rect.Top -lt $Bitmap.Height*0.16 -and $_.Rect.Width -lt 0.65*$Bitmap.Width -and
        $_.Text.Length -ge 2 -and $_.Text.Length -le 45 -and $_.Text -notmatch '^(图片|搜索|文件|消息|聊天记录|群成员|[0-9: ]+)$|https?://'
    } | Sort-Object {$_.Rect.Height} -Descending | Select-Object -First 1
    if (!$title) {return}
    $group=($title.Text -replace '\s','') -match '群(?:聊)?[(（]\d+[)）]$'
    if ($dialogs.Count -ge 2 -or ($group -and ($hint -or $anchors.Count -or $dialogs.Count)) -or
        ($hint -and $dialogs.Count) -or ($anchors.Count -and $dialogs.Count)) {
        $Stats.ChatCheck=$true
        $head=Get-SpanBox $title 0 $title.Text.Length $Bitmap $sx $sy
        [pscustomobject]@{Kind='聊天标题';Level=$level;Reason='顶栏和下方对话布局相符，核对群名、联系人和备注。';Text=$title.Text;Rect=$head;Mask=$false}
        foreach ($b in $dialogs) {
            $label=$Rows | Where-Object {
                $_.Rect.Bottom -le $b.Top -and $b.Top-$_.Rect.Bottom -le 1.6*$b.Height -and
                $_.Rect.Top -gt $head.Bottom -and $_.Rect.Height -lt 0.9*$b.Height -and
                [Math]::Abs($_.Rect.Left-$b.Left) -lt 1.4*$b.Height -and $_.Text.Length -le 22 -and $_.Text -notmatch '[:：]'
            } | Select-Object -Last 1
            if ($label) {
                $nameBox=Get-SpanBox $label 0 $label.Text.Length $Bitmap $sx $sy
                [pscustomobject]@{Kind='疑似发言人';Level=$level;Reason='气泡上方的小字，核对是否为署名。';Text=$label.Text;Rect=$nameBox;Mask=$false}
            }
        }
    }
}

function Find-Rows($Rows,$Bitmap,$Markers,$Team,$sx,$sy,$Stats) {
    $ordered=@($Rows | Sort-Object {$_.Rect.Top})
    Find-ChatContext $ordered $Bitmap $Team $sx $sy $Stats
    $used=@{}
    $noticeY=0
    foreach ($r in $ordered) {
        if (($r.Text -replace ' ','') -match '撤回了一条消息' -and
            [Math]::Abs($r.Rect.Left+$r.Rect.Width/2-$Bitmap.Width/2) -lt 0.09*$Bitmap.Width) { $noticeY=$r.Rect.Top }
    }
    for ($i=0;$i -lt $ordered.Count;$i++) {
        $row=$ordered[$i]
        $box=$row.Rect
        $urls=[regex]::Matches($row.Text,'(?i)https?\s*:\s*/\s*/\s*[a-z0-9\[][a-z0-9._~:/?#\[\]@!$&''()*+,;=%-]*')
        foreach ($url in $urls) {
            $end=$url.Index+$url.Length
            $value=$url.Value -replace ' ',''
            $head=Get-SpanBox $row $url.Index $end $Bitmap $sx $sy
            $last=$box
            $tails=@()
            for ($j=$i+1;$end -eq $row.Text.Length -and $j -lt $ordered.Count;$j++) {
                $next=$ordered[$j]
                $b=$next.Rect
                $h=$last.Height
                $gap=$b.Top-$last.Bottom
                if ($gap -gt 0.68*$h) { break }
                if ($b.Top -lt $last.Top+0.45*$h) { continue }
                if ([Math]::Abs($b.Left-$box.Left) -gt 0.8*$h) { continue }
                $boundary=$value -match '[/?&=#%_-]$'
                if ($used[$j] -or $gap -lt -0.18*$h -or $b.Height -lt 0.65*$h -or $b.Height -gt 1.45*$h -or
                    $b.Right -gt $box.Right+$h -or ($last.Width -lt 0.78*$box.Width -and !$boundary) -or
                    $next.Text -notmatch '^(?!https?:)[a-z0-9._~/?#%=&+:-]+$' -or
                    (!$boundary -and $next.Text -notmatch '^[-_/?#%=&]' -and
                     !($value -match "^https?://[^/]+/" -and $next.Text -match '[-_/?#%=&.]') -and
                     !($value -match "^https?://[^/]+/" -and $value.Length -ge 24 -and $next.Text.Length -ge 6 -and $last.Width -ge 10*$h))) { break }
                $tails+=Get-SpanBox $next 0 $next.Text.Length $Bitmap $sx $sy
                $value+=$next.Text
                $used[$j]=$true
                $last=$b
            }
            $level=if ($Team) {0} else {1}
            $why='网址可能包含分享参数，请核对折行末尾和公开范围。'
            foreach ($m in (Find-Candidates $value $Markers $Team)) {
                if ($m.Kind -ne '路径' -and $m.Level -ge $level -and $m.Level -gt 0) {
                    $level=$m.Level
                    $why=$m.Kind+'：'+$m.Reason
                }
            }
            [pscustomobject]@{Kind='网址';Level=$level;Reason=$why;Text=$value;Rect=$head;Tails=$tails;Mask=$false}
        }
        $candidates=@(Find-Candidates $row.Text $Markers $Team)
        if (!$Team) {
            foreach ($m in [regex]::Matches($row.Text,'[“「"]\s*([^”」"\n]{1,24})[”」"]\s*撤\s*回\s*了\s*一\s*条\s*消\s*息|姓\s*名\s*[:：=]\s*([\u3400-\u9fff]{2,4})(?![\u3400-\u9fff])')) {
                $g=if ($m.Groups[1].Success) {$m.Groups[1]} else {$m.Groups[2]}
                $candidates+=[pscustomobject]@{Kind='姓名／昵称';Level=1;Reason='撤回通知或姓名字段可能标明个人身份。';Text=$g.Value;Start=$g.Index;End=$g.Index+$g.Length}
            }
            if ($box.Top -lt $noticeY -and [Math]::Abs($box.Left+$box.Width/2-$Bitmap.Width/2) -lt 0.09*$Bitmap.Width -and
                $box.Top+$box.Height/2 -lt 0.16*$Bitmap.Height -and
                $row.Text -match '^(?!(?:聊天记录|文件传输|消息列表|工作群|星期[一二三四五六日])$)[\u3400-\u9fff]{2,4}$') {
                $candidates+=[pscustomobject]@{Kind='聊天标题';Level=1;Reason='顶部居中短标题及撤回通知，可能是昵称。';Text=$row.Text;Start=0;End=$row.Text.Length}
            }
        }
        foreach ($c in $candidates) {
            if (@($urls | Where-Object {$c.Start -ge $_.Index -and $c.End -le $_.Index+$_.Length}).Count) { continue }
            if ($used[$i] -and $c.Kind -eq '路径') { continue }
            $rect=Get-SpanBox $row $c.Start $c.End $Bitmap $sx $sy
            [pscustomobject]@{Kind=$c.Kind;Level=$c.Level;Reason=$c.Reason;Text=$c.Text;Rect=$rect;Mask=$false}
        }
    }
}

function Get-Report($Bitmap,$Language,[string[]]$Keywords,[bool]$Team=$false,[bool]$Fine=$false) {
    $passes = @($Language)
    $english = $languages | Where-Object LanguageTag -like 'en-*' | Select-Object -First 1
    if ($english -and $Language.LanguageTag -notlike 'en-*') { $passes = @($english,$Language) }
    $markers = @(New-Markers $Keywords)
    $stats=@{Lines=0;QuoteCheck=$false;ChatCheck=$false}
    $scales = @(1.0)
    $maxEdge=[Math]::Max($Bitmap.Width,$Bitmap.Height)
    if ($Fine -and $maxEdge -lt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension * 0.9) {
        $scales += 1.7
    }
    $raw = @(foreach ($pass in $passes) {
        foreach ($scale in $scales) { Find-TextInLanguage $Bitmap $pass $markers $Team $stats $scale }
    })
    # Prefer a strong finding over a neutral filename on the same token. Include the union
    # of language-pass boxes when they cover essentially the same words.
    $found = [Collections.Generic.List[object]]::new()
    $ordered = @($raw | Sort-Object @{Expression='Level';Descending=$true},
        @{Expression={if ($_.Kind -eq '自定义词') {0} elseif ($_.Kind -eq '文件名') {2} else {1}}},
        @{Expression={$_.Rect.Width};Descending=$true},@{Expression={$_.Rect.Top}})
    foreach ($hit in $ordered) {
        $duplicate=$false
        foreach ($other in $found) {
            if ($other.Rect.Bottom -lt $hit.Rect.Top -or $other.Rect.Top -gt $hit.Rect.Bottom) { continue }
            if (($hit.Kind -eq '网址') -ne ($other.Kind -eq '网址')) { continue }
            $inter = [Drawing.Rectangle]::Intersect($other.Rect,$hit.Rect)
            $sizeA=$other.Rect.Width*$other.Rect.Height
            $sizeB=$hit.Rect.Width*$hit.Rect.Height
            $area=$inter.Width*$inter.Height
            if ($area -lt 0.68*[Math]::Min($sizeA,$sizeB)) { continue }
            $sameBox=$area -ge 0.64*[Math]::Max($sizeA,$sizeB)
            if (($hit.Kind -eq $other.Kind -and ($sameBox -or $hit.Text -eq $other.Text)) -or
                ($hit.Level -lt $other.Level -and ($sameBox -or ($hit.Level -eq 0 -and $sizeA -gt $sizeB)))) {
                if ($hit.Kind -eq '网址') { $other.Tails+=@($hit.Tails) }
                if ($sameBox) { $other.Rect=[Drawing.Rectangle]::Union($other.Rect,$hit.Rect) }
                $duplicate=$true
                break
            }
        }
        if (!$duplicate) { $found.Add($hit) }
    }
    $links=@($found.ToArray() | Where-Object Kind -eq '网址')
    foreach ($path in @($found.ToArray() | Where-Object Kind -eq '路径')) {
        foreach ($link in $links) {
            foreach ($part in (Get-Parts $link)) {
                $common=[Drawing.Rectangle]::Intersect($part,$path.Rect)
                if ($common.Width -gt 0.85*$path.Rect.Width -and $common.Height -gt 0.7*$path.Rect.Height) {
                    [void]$found.Remove($path)
                }
            }
        }
    }
    $hits=@($found.ToArray() | Sort-Object @{Expression='Level';Descending=$true},@{Expression={$_.Rect.Top}},@{Expression={$_.Rect.Left}})
    [pscustomobject]@{Hits=$hits; Lines=$stats.Lines; QuoteCheck=$stats.QuoteCheck; ChatCheck=$stats.ChatCheck; Team=$Team; Passes=$passes.Count*$scales.Count;
        High=@($hits | Where-Object Level -eq 2).Count
        Mid=@($hits | Where-Object Level -eq 1).Count
        Low=@($hits | Where-Object Level -eq 0).Count}
}
function Get-Verdict($Report) {
    if (!$Report.Lines) { return '未识别到文字，无法判断。请核对小字、图标和遮挡边缘。' }
    if ($Report.High) { return "仍有 $($Report.High) 项必须遮挡，先别发送。" }
    if ($Report.Mid) { return "还有 $($Report.Mid) 项建议遮挡，请确认接收人能否查看。" }
    if ($Report.Low) { return '仅命中可保留项；发送前还要人工核对画面。' }
    return '已识别到文字，未命中规则。请人工核对，不能据此判定安全。'
}
function Assert-LocalPath([string]$Path) {
    $full=[IO.Path]::GetFullPath($Path)
    if ($full -notmatch '^[a-zA-Z]:\\' -or $full.Substring(2).Contains(':')) { throw '请使用本机普通文件，不支持网络路径或备用数据流。' }
    $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($full))
    if ($drive.DriveType -eq 'Network') { throw '请先保存到本地磁盘，再进行检查。' }
}
function New-Redaction($Bitmap, $Masks) {
    $output = [Drawing.Bitmap]::new($Bitmap.Width,$Bitmap.Height,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $graphics = [Drawing.Graphics]::FromImage($output)
        try {
            $graphics.Clear([Drawing.Color]::White)
            $graphics.DrawImageUnscaled($Bitmap,0,0)
            foreach ($hit in $Masks) {
                if ($hit.Mask) { foreach ($part in (Get-Parts $hit)) { $graphics.FillRectangle([Drawing.Brushes]::Black,$part) } }
            }
        } finally { $graphics.Dispose() }
        $output
    } catch { $output.Dispose(); throw }
}
function Write-Copy($Bitmap,$Masks,[string]$Path) {
    Assert-LocalPath $Path
    if ([IO.Path]::GetExtension($Path) -ne '.png') { throw '请使用 .png 扩展名。' }
    $output = New-Redaction $Bitmap $Masks
    try {
        $file = [IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $output.Save($file,[Drawing.Imaging.ImageFormat]::Png) } finally { $file.Dispose() }
    } finally { $output.Dispose() }
}
# Deliberately read the newly encoded file. No checked state or original OCR text is used.
function Read-CopyReport([string]$Path,$Language,[string[]]$Keywords,[bool]$Team=$false,[bool]$Fine=$false) {
    $actual = Read-Pixels $Path
    try { Get-Report $actual $Language $Keywords $Team $Fine } finally { $actual.Dispose() }
}
function New-Demo($Language) {
    $bitmap = [Drawing.Bitmap]::new(1150,790)
    $g = [Drawing.Graphics]::FromImage($bitmap)
    $font = [Drawing.Font]::new('Segoe UI',24)
    $chineseFont = [Drawing.Font]::new('Microsoft YaHei',24)
    try {
        $g.Clear([Drawing.Color]::White)
        $g.TextRenderingHint = 'AntiAliasGridFit'
        $lines = @('MOCK SCREENSHOT   /   Rendering console','File: autumn-preview.safetensors','Path: C:\MockStudio\Assets\Drafts','Account: demo-operator','Email: demo.operator@example.com','Preset: Amber Lantern','File: demo_v2-nsfw-preview.safetensors','File: client-internal-demo','File: secret-demo','Host: 127.0.0.1:8080','Model: flux-dev.safetensors')
        if ($Language.LanguageTag -like 'zh-*') { $lines += '账号：虚构用户    项目：琥珀灯塔' }
        for ($i=0;$i -lt $lines.Count;$i++) {
            $lineFont = if ($i -eq 11) { $chineseFont } else { $font }
            $g.DrawString($lines[$i],$lineFont,[Drawing.Brushes]::Black,36,18+63*$i)
        }
    } finally { $g.Dispose(); $font.Dispose(); $chineseFont.Dispose() }
    $bitmap
}
$languages = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
if (!$languages.Count) { throw 'Windows 未安装 OCR 语言。请在系统语言设置中安装所需语言的 OCR 组件。' }
$language = $languages | Where-Object LanguageTag -eq 'zh-Hans-CN' | Select-Object -First 1
if (!$language) { $language = $languages | Select-Object -First 1 }



if ($SelfTest) {
    function Get-SyntheticHash([string]$File) {
        $algorithm=[Security.Cryptography.SHA256]::Create()
        $inputStream=[IO.File]::OpenRead($File)
        try { return [BitConverter]::ToString($algorithm.ComputeHash($inputStream)) }
        finally { $inputStream.Dispose(); $algorithm.Dispose() }
    }

    function Need($ok,$message) { if (!$ok) { throw "TEST: $message" } }
    $markerSet=@(New-Markers @('琥珀灯塔','Amber Lantern','星光Echo'))
    $cases=@(
        @('demo_v2-nsfw-preview','敏感标签',2,2),
        @('demo-v2_n.s.f.w','敏感标签',2,2),
        @('secret-demo','保密标记',2,2),
        @('CLIENT - internal_demo','内部信息',2,1),
        @('客户 内部','内部信息',2,1),
        @('xx_星-光/E_c.h O','自定义词',2,2),
        @('AMBER-LANTERN','自定义词',2,2),
        @('C:\MockStudio\Assets\Drafts','路径',1,0),
        @('C:\Users\fictional\demo','用户目录',2,1),
        @('/home/demo/gallery','用户目录',2,1),
        @('127.0.0.1:8787','本机地址',0,0),
        @('localhost','本机地址',0,0),
        @('192.168.44.22:5000','内网地址',2,1),
        @('annual.pdf','文件名',0,0),
        @('model-v2.gguf','模型名',0,0),
        @('Qwen3-8B','模型名',0,0),
        @('demo-operator@example.org','邮箱',2,1),
        @('用户名: demo123','账号',2,1),
        @('api_key: ONLY_A_SAMPLE','访问凭据',2,2)
    )
    foreach ($case in $cases) {
        foreach ($teamMode in @($false,$true)) {
            $out=@(Find-Candidates $case[0] $markerSet $teamMode)
            $expected=$case[2+[int]$teamMode]
            Need ($out | Where-Object { $_.Kind -eq $case[1] -and $_.Level -eq $expected -and $_.Reason }) "wrong rule / level: $($case[0])"
            Need (!($out | Where-Object { $_.Level -gt $expected })) "unexpected escalation: $($case[0])"
        }
    }
    Need (!@(Find-Candidates 'secretary approved here' $markerSet $false).Count) 'ordinary text classified as secret'
    Need (!@(Find-Candidates 'Blue sky' $markerSet $false).Count) 'ordinary text classified'
    Write-Host "PASS rules: $($cases.Count) fixtures x 2 audiences + 2 neutral controls"
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('privacy-test-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($temporary)
    $source = Join-Path $temporary 'synthetic.png'
    $partial = Join-Path $temporary 'partial.png'
    $full = Join-Path $temporary 'full.png'
    $demo = New-Demo $language
    $keys = @('Amber Lantern','琥珀灯塔')
    try {
        $demo.Save($source,[Drawing.Imaging.ImageFormat]::Png)
        $before = (Get-SyntheticHash $source)
        $bitmap = Read-Pixels $source
        try {
            $src = Get-Report $bitmap $language $keys
            $hits=$src.Hits
            Write-Host "Source sampled $($src.Lines) lines ($($src.Passes) passes). High $($src.High), medium $($src.Mid), low $($src.Low)."
            foreach ($kind in @('账号','邮箱','路径','模型名','本机地址','自定义词','内部信息','保密标记','敏感标签')) {
                Need ($hits | Where-Object { $_.Kind -eq $kind -and $_.Reason }) "missing OCR result: $kind"
            }
            foreach ($expected in @('autumn-preview.safetensors','C:\MockStudio\Assets\Drafts','demo-operator','demo.operator@example.com','Amber Lantern')) {
                Need ($hits | Where-Object { ($_.Text -replace '\s','') -eq ($expected -replace '\s','') }) "missing OCR text: $expected"
            }
            if ($language.LanguageTag -like 'zh-*') {
                Need ($hits | Where-Object { $_.Kind -eq '自定义词' -and ($_.Text -replace '\s','') -eq '琥珀灯塔' }) 'missing Chinese custom word'
            }
            $teamReview = Get-Report $bitmap $language $keys $true
            Need ($teamReview.High -lt $src.High) 'audience did not change the report'
            Write-Host "PASS teammate view: high $($teamReview.High), medium $($teamReview.Mid), low $($teamReview.Low)"
            # Mask the email and only the right edge of a sensitive filename.
            $suffix = [pscustomobject]@{Mask=$true;Rect=[Drawing.Rectangle]::new(420,400,340,46)}
            $email = $hits | Where-Object Kind -eq '邮箱' | Select-Object -First 1
            $email.Mask = $true
            Write-Copy $bitmap @($email,$suffix) $partial
            $left = Read-CopyReport $partial $language $keys
            Need (!($left.Hits | Where-Object Kind -eq '邮箱')) 'email survived a real mask'
            Need ($left.Hits | Where-Object { $_.Kind -eq '敏感标签' -and $_.Level -eq 2 }) 'visible sensitive prefix not found after hiding the suffix'
            Need ($left.High -gt 0) 'partial redaction failed to warn'
            Write-Host "PASS reopened partial PNG: suffix hidden, prefix detected; email gone, $($left.High) high remain."
            foreach ($hit in $hits) { $hit.Mask=($hit.Level -eq 2) }
            $refused=$false
            try { Write-Copy $bitmap $hits $source } catch [IO.IOException] { $refused=$true }
            Need $refused 'existing source not protected'
            Write-Copy $bitmap $hits $full
            $done = Read-CopyReport $full $language $keys
            Need ($done.High -eq 0) 'unexpected remaining high findings'
            Need ($done.Lines -gt 0) 'non-masked text not recognized'
            Need ($done.Hits | Where-Object Kind -eq '本机地址') 'loopback control vanished'
            Need ($done.Hits | Where-Object Kind -eq '模型名') 'neutral model vanished'
            $redacted = Read-Pixels $full
            try {
                Need ($redacted.Width -eq $bitmap.Width -and $redacted.Height -eq $bitmap.Height) 'output changed dimensions'
                foreach ($hit in $hits) {
                    if (!$hit.Mask) {continue}
                    foreach ($pos in @(0.0,0.5,0.99)) {
                        $x=$hit.Rect.Left+[int][math]::Floor($hit.Rect.Width*$pos)
                        $y=$hit.Rect.Top+[int][math]::Floor($hit.Rect.Height*$pos)
                        Need ($redacted.GetPixel($x,$y).ToArgb() -eq [Drawing.Color]::Black.ToArgb()) 'mask is not solid black'
                    }
                }
                Need ($redacted.GetPixel(0,0).ToArgb() -eq $bitmap.GetPixel(0,0).ToArgb()) 'unselected pixel changed'
            } finally { $redacted.Dispose() }
            Need ((Get-SyntheticHash $source) -eq $before) 'source changed'
            Need ((Get-SyntheticHash $full) -ne $before) 'source and output identical'
            Write-Host "PASS reopened redacted PNG: $($done.High) high; original SHA256 unchanged; overwrite blocked; black mask, size and outside pixel verified."
            $blank=[Drawing.Bitmap]::new(700,160)
            $gfx=[Drawing.Graphics]::FromImage($blank)
            $font=[Drawing.Font]::new('Segoe UI',28)
            try {
                $gfx.Clear([Drawing.Color]::White)
                $none = Get-Report $blank $language @()
                Need (!$none.Lines -and !$none.Hits.Count) 'blank should show no recognized text'
                $gfx.DrawString('A quiet summer morning',$font,[Drawing.Brushes]::Black,28,26)
                $safe = Get-Report $blank $language @() $false $true
                Need ($safe.Lines -and !$safe.Hits.Count) 'readable neutral text should not trigger a rule'
                Need ((Get-Verdict $safe) -ne (Get-Verdict $none)) 'blank and unmatched must have distinct labels'
                Write-Host "PASS blank versus neutral image, fine scan $($safe.Passes) passes"
            } finally { $font.Dispose(); $gfx.Dispose(); $blank.Dispose() }
        } finally { $bitmap.Dispose() }
    } finally {
        $demo.Dispose()
        # The only test files are the three synthetic PNGs created in this invocation.
        foreach ($tmp in @($source,$partial,$full)) { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
        [IO.Directory]::Delete($temporary,$false)
    }
    return
}

if ($UiTest) { [Windows.Forms.Application]::SetUnhandledExceptionMode([Windows.Forms.UnhandledExceptionMode]::ThrowException) }
[Windows.Forms.Application]::EnableVisualStyles()
# Handle the paste keystroke only in this active editor, using WinForms'
# normal native text controls and file-dialog keyboard routing elsewhere.
Add-Type -ReferencedAssemblies @([Windows.Forms.Form].Assembly.Location,[Drawing.Point].Assembly.Location) -TypeDefinition @'
using System;
using System.Windows.Forms;
public sealed class ScreenshotPrivacyWindow : Form {
    public event EventHandler RequestImagePaste;
    public static bool IsImagePaste(Keys keyData, Control focused, bool isEditorActive) {
        if (!isEditorActive || keyData != (Keys.Control | Keys.V)) return false;
        while (focused is ContainerControl) {
            Control nested = ((ContainerControl)focused).ActiveControl;
            if (nested == null || nested == focused) break;
            focused = nested;
        }
        return !(focused is TextBoxBase)
            && !(focused is ComboBox && ((ComboBox)focused).DropDownStyle != ComboBoxStyle.DropDownList);
    }
    public bool DispatchImagePaste(Keys keyData, Control focused, bool isEditorActive) {
        if (!IsImagePaste(keyData, focused, isEditorActive)) return false;
        EventHandler callback = RequestImagePaste;
        if (callback != null) callback(this, EventArgs.Empty);
        return true;
    }
    protected override bool ProcessCmdKey(ref Message message, Keys keyData) {
        if (DispatchImagePaste(keyData, ActiveControl, ActiveForm == this && Enabled)) return true;
        return base.ProcessCmdKey(ref message, keyData);
    }
}
'@
$form = [ScreenshotPrivacyWindow]::new()
$form.Text = '发截图前  ·  本地隐私检查 V2.3'
$space=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.ClientSize = [Drawing.Size]::new([Math]::Min(1280,$space.Width-28),[Math]::Min(780,$space.Height-58))
$form.MinimumSize = [Drawing.Size]::new(1080,650)
$form.StartPosition = 'CenterScreen'
$form.Font = [Drawing.Font]::new('Microsoft YaHei UI',10)
$form.BackColor = [Drawing.Color]::FromArgb(245,247,250)
$form.AllowDrop = $true
$state = @{ Bitmap=$null; Hits=@(); Area=[Drawing.Rectangle]::Empty; Start=$null; Drag=$null; Updating=$false; Report=$null; Basis='原图'; Dirty=$false; Stale=$false; Note=''; Error=$false; Failure=''; Busy=''; ClipboardNotice=''; ClipboardFixture=$null }
$layout = [Windows.Forms.TableLayoutPanel]::new()
$layout.Dock = 'Fill'
$layout.Padding = [Windows.Forms.Padding]::new(18,12,18,14)
$layout.ColumnCount = 2
$layout.RowCount = 4
[void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',452))
foreach ($rowHeight in @(46,48)) { [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$rowHeight)) }
[void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
[void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',54))
$form.Controls.Add($layout)
function New-Flow {
    $flow = [Windows.Forms.FlowLayoutPanel]::new()
    $flow.Dock = 'Fill'
    $flow.WrapContents = $false
    $flow
}
function Add-Button($Parent,$Text,$Width) {
    $button = [Windows.Forms.Button]::new()
    $button.Text = $Text
    $button.Size = [Drawing.Size]::new($Width,34)
    $button.Margin = [Windows.Forms.Padding]::new(0,3,8,0)
    $button.FlatStyle = 'Flat'
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(202,211,222)
    $button.BackColor = [Drawing.Color]::White
    [void]$Parent.Controls.Add($button)
    $button
}
function Add-Label($Parent,$Text) {
    $label = [Windows.Forms.Label]::new()
    $label.AutoSize = $true
    $label.Text = $Text
    $label.Margin = [Windows.Forms.Padding]::new(0,9,8,0)
    [void]$Parent.Controls.Add($label)
    $label
}
$toolbar = New-Flow
$layout.Controls.Add($toolbar,0,0)
$layout.SetColumnSpan($toolbar,2)
$title = Add-Label $toolbar '发截图前'
$title.Font = [Drawing.Font]::new($form.Font.FontFamily,15,[Drawing.FontStyle]::Bold)
$title.Margin = [Windows.Forms.Padding]::new(0,4,24,0)
$open = Add-Button $toolbar '打开图片' 88
$paste = Add-Button $toolbar '粘贴截图' 92
$paste.AccessibleDescription='也可以在主窗口按 Ctrl+V 粘贴一张剪贴板图片。'
$pasteTip=[Windows.Forms.ToolTip]::new()
$pasteTip.SetToolTip($paste,'从剪贴板导入图片（Ctrl+V）')
$demoButton = Add-Button $toolbar '虚构示例' 88
$scan = Add-Button $toolbar '重新识别' 92

$clear = Add-Button $toolbar '清空图片' 92
$preview = Add-Button $toolbar '预检遮挡' 106
$export = Add-Button $toolbar '导出 PNG 并复查' 170
$export.BackColor = [Drawing.Color]::FromArgb(26,78,148)
$export.ForeColor = [Drawing.Color]::White
$manual = [Windows.Forms.CheckBox]::new()
$manual.Text = '手动画框'
$manual.AutoSize = $true
$manual.Margin = [Windows.Forms.Padding]::new(12,8,0,0)
[void]$toolbar.Controls.Add($manual)
$options = New-Flow
$layout.Controls.Add($options,0,1)
$layout.SetColumnSpan($options,2)
$null = Add-Label $options '分享场景'
$scene = [Windows.Forms.ComboBox]::new()
$scene.AccessibleName='分享给谁'
$scene.DropDownStyle='DropDownList'
$scene.Width=112
$scene.Margin = [Windows.Forms.Padding]::new(0,6,16,0)
[void]$scene.Items.Add('公开发帖')
[void]$scene.Items.Add('发给同事')
$scene.SelectedIndex=0
[void]$options.Controls.Add($scene)
$null = Add-Label $options '敏感词（逗号分隔）'
$keywordInput = [Windows.Forms.TextBox]::new()
$keywordInput.Width = 226
$keywordInput.Margin = [Windows.Forms.Padding]::new(0,6,12,0)
$keywordInput.AccessibleName = '自定义敏感词，用逗号分隔'
[void]$options.Controls.Add($keywordInput)
$null = Add-Label $options 'OCR 语言'
$languagePicker = [Windows.Forms.ComboBox]::new()
$languagePicker.Width = 100
$languagePicker.DropDownStyle = 'DropDownList'
$languagePicker.Margin = [Windows.Forms.Padding]::new(0,6,12,0)
foreach ($installed in $languages) { [void]$languagePicker.Items.Add($installed.LanguageTag) }
$languagePicker.SelectedItem = $language.LanguageTag
[void]$options.Controls.Add($languagePicker)

$fine = [Windows.Forms.CheckBox]::new()
$fine.Text = '加强小字识别'
$fine.AutoSize=$true
$fine.Margin = [Windows.Forms.Padding]::new(0,8,0,0)
[void]$options.Controls.Add($fine)
$canvas = [Windows.Forms.PictureBox]::new()
$canvas.Dock = 'Fill'
$canvas.BackColor = [Drawing.Color]::FromArgb(224,231,239)
$canvas.AllowDrop = $true
$canvas.Margin = [Windows.Forms.Padding]::new(0,0,12,0)
$layout.Controls.Add($canvas,0,2)
$sidebar = [Windows.Forms.TableLayoutPanel]::new()
$sidebar.Dock = 'Fill'

$sidebar.RowCount=4
foreach ($h in @(31,42)) { [void]$sidebar.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$h)) }
[void]$sidebar.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
[void]$sidebar.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',44))
$layout.Controls.Add($sidebar,1,2)
function Add-Note($Parent,$Row) {
    $l=[Windows.Forms.Label]::new()
    $l.Dock='Fill'
    $l.TextAlign='MiddleLeft'
    $l.Margin=[Windows.Forms.Padding]::new(0)
    $Parent.Controls.Add($l,0,$Row)
    $l
}
$heading=Add-Note $sidebar 0
$heading.Font = [Drawing.Font]::new($form.Font.FontFamily,10,[Drawing.FontStyle]::Bold)
$note=Add-Note $sidebar 1
$note.Font = [Drawing.Font]::new($form.Font.FontFamily,9)
$ink=[Drawing.Color]::FromArgb(35,48,66)
$muted=[Drawing.Color]::FromArgb(75,90,106)
$list=[Windows.Forms.ListBox]::new()
$list.AccessibleName='风险与原因，单击或空格切换遮挡'
$list.Dock='Fill'
$list.IntegralHeight=$false
$list.DrawMode='OwnerDrawFixed'
$list.BorderStyle='FixedSingle'
$list.ItemHeight=72
$list.Margin=[Windows.Forms.Padding]::new(0,0,0,4)
# Give every completed or pending check a visible result, even when there are no list entries.
$resultBody=[Windows.Forms.TableLayoutPanel]::new()
$resultBody.Dock='Fill'; $resultBody.Margin=[Windows.Forms.Padding]::new(0)
$resultBody.ColumnCount=1; $resultBody.RowCount=2
[void]$resultBody.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$resultBody.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',0))
[void]$resultBody.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
$sidebar.Controls.Add($resultBody,0,2)
$resultCard=[Windows.Forms.TableLayoutPanel]::new()
$resultCard.Dock='Fill'; $resultCard.Margin=[Windows.Forms.Padding]::new(0,0,0,6)
$resultCard.Padding=[Windows.Forms.Padding]::new(14,9,13,8)
$resultCard.ColumnCount=1; $resultCard.RowCount=2
[void]$resultCard.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$resultCard.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',40))
[void]$resultCard.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',60))
$resultBody.Controls.Add($resultCard,0,0)
$resultTitle=Add-Note $resultCard 0
$resultTitle.Font=[Drawing.Font]::new($form.Font.FontFamily,11,[Drawing.FontStyle]::Bold)
$resultText=Add-Note $resultCard 1
$resultText.Font=$note.Font
$resultText.ForeColor=$muted
$resultBody.Controls.Add($list,0,1)
# Present the latest report, not the number of selected masks or the retained rows.
function Get-ResultCard {
    if ($state.Busy) { return @('正在检查…',$state.Busy,'neutral') }
    if ($state.Error) {
        $name=if ($state.Failure) {$state.Failure} else {'检查失败'}
        return @($name,'本次没有有效结论。请检查图片或点「重新识别」再试。','caution')
    }
    if (!$state.Bitmap) { return @('尚未开始检查','拖入一张图片、点击「打开图片」，或用虚构示例试用。','neutral') }
    if ($state.Dirty) { return @('需要重新检查','识别条件已改动。按回车或点「重新识别」更新。','caution') }
    if ($state.Stale) { return @('遮挡选区已更新','请点「预检遮挡」或导出后重新检查。','neutral') }
    $r=$state.Report
    if (!$r) { return @('等待检查','点「重新识别」，查看这张图片的检查结果。','neutral') }
    $phase=switch ($state.Basis) {
        '遮挡预检' { '预检完成' }
        '副本复查' { '复查完成' }
        default { '检查完成' }
    }
    if ($state.Basis -ne '原图') {
        $covers=@(foreach ($item in $state.Hits) { if ($item.Mask) { Get-Parts $item } })
        foreach ($link in $state.Links) {
            $touch=$false
            $missing=$false
            foreach ($part in (Get-Parts $link)) {
                $full=$false
                foreach ($cover in $covers) {
                    if ($cover.IntersectsWith($part)) { $touch=$true }
                    if ($cover.Contains($part)) { $full=$true }
                }
                if (!$full) { $missing=$true }
            }
            if ($touch -and $missing) { return @('网址可能只遮住了一部分','请核对每行尾部，无格式残片可能无法再次识别。','caution') }
        }
    }
    if ($r.QuoteCheck -or $state.QuoteCheck) { return @('请核对引用署名','竖线后的署名边界不清，请在冒号前手动画框，保留引文。','caution') }
    if ($r.ChatCheck -or $state.ChatCheck) { return @('请核对聊天区域','检查顶栏、头像、气泡上方和引用署名。只向获授权者分享。','caution') }
    if (!$r.Lines) { return @("$phase，未识别到文字",'这不表示图片安全，请看一遍小字、头像、二维码和遮挡边缘。','caution') }
    if (!$r.High -and !$r.Mid) {
        if ($r.Low) {return @("$phase，未发现明显隐私风险",'残片可能无法识别，请核对网址尾部、昵称和客户标题。','pass')}
        $name=if ($state.Basis -eq '原图') {'检查完成，未发现明显隐私风险'} else {"$phase，未发现明显残留风险"}
        return @($name,'请核对网址尾部、昵称和客户标题，必要时添加自定义词。','pass')
    }
}
function Update-ResultCard {
    $card=@(Get-ResultCard)
    if (!$card.Count) {
        $resultCard.Visible=$false
        $resultBody.RowStyles[0].Height=0
    } else {
        $resultTitle.Text=$card[0]; $resultText.Text=$card[1]
        switch ($card[2]) {
            'pass' { $resultCard.BackColor=[Drawing.Color]::FromArgb(232,245,238); $resultTitle.ForeColor=[Drawing.Color]::FromArgb(24,83,55) }
            'caution' { $resultCard.BackColor=[Drawing.Color]::FromArgb(255,246,225); $resultTitle.ForeColor=[Drawing.Color]::FromArgb(123,64,12) }
            default { $resultCard.BackColor=[Drawing.Color]::FromArgb(233,238,247); $resultTitle.ForeColor=$ink }
        }
        $resultBody.RowStyles[0].Height=[Math]::Max(95,5*$form.Font.Height)
        $resultCard.Visible=$true
    }
    $list.Visible=$state.Hits.Count -gt 0 -and !$state.Busy
}
function Begin-Check([string]$Phase) {
    $state.Busy=$Phase
    $form.UseWaitCursor=$true
    Update-Status
    $form.Refresh()
}
$actions=New-Flow
$sidebar.Controls.Add($actions,0,3)
$required=Add-Button $actions '遮挡必须项' 112
$all=Add-Button $actions '全部遮挡' 102
$none=Add-Button $actions '取消全部' 102
$status=Add-Note $layout 3
$layout.SetColumnSpan($status,2)
$reasonFont=[Drawing.Font]::new($form.Font.FontFamily,9)
$heavy=[Drawing.Font]::new($form.Font.FontFamily,9,[Drawing.FontStyle]::Bold)
$tf=[Windows.Forms.TextFormatFlags]'EndEllipsis,NoPrefix,SingleLine,VerticalCenter,NoPadding'
$wrapFlags=[Windows.Forms.TextFormatFlags]'WordBreak,NoPrefix,EndEllipsis,NoPadding'
$list.Add_DrawItem({
    param($sender,$e)
    $idx=$e.Index
    if ($idx -lt 0 -or $idx -ge $state.Hits.Count) {return}
    $item=$state.Hits[$idx]
    $bounds=$e.Bounds
    $g=$e.Graphics
    $y=$bounds.Top; $w=$bounds.Width
    $bg=if (($e.State -band [Windows.Forms.DrawItemState]::Selected)) {[Drawing.Brushes]::AliceBlue} else {[Drawing.Brushes]::White}
    $g.FillRectangle($bg,$bounds)
    $g.DrawLine([Drawing.Pens]::Gainsboro,8,$bounds.Bottom-1,$w-8,$bounds.Bottom-1)
    $checkState=if ($item.Mask) {[Windows.Forms.VisualStyles.CheckBoxState]::CheckedNormal} else {[Windows.Forms.VisualStyles.CheckBoxState]::UncheckedNormal}
    [Windows.Forms.CheckBoxRenderer]::DrawCheckBox($g,[Drawing.Point]::new(10,$y+11),$checkState)
    $tone=if ($item.Mask -or $item.Level -lt 0) {$muted} else {$tones[$item.Level]}
    $tag=if ($item.Mask) {'已选遮挡'} elseif ($item.Level -lt 0) {'手动选区'} else {$levels[$item.Level]}
    [Windows.Forms.TextRenderer]::DrawText($g,$tag,$heavy,[Drawing.Rectangle]::new(34,$y+3,66,28),$tone,$tf)
    $desc=if ($item.Mask) {$item.Kind} else {$item.Kind+'  ·  '+$item.Text}
    [Windows.Forms.TextRenderer]::DrawText($g,$desc,$form.Font,[Drawing.Rectangle]::new(101,$y+3,$w-109,28),$ink,$tf)
    [Windows.Forms.TextRenderer]::DrawText($g,$item.Reason,$reasonFont,[Drawing.Rectangle]::new(34,$y+31,$w-45,39),$muted,$wrapFlags)
})
function Show-Error($Message) {
    if ($UiTest) {throw $Message}
    [void][Windows.Forms.MessageBox]::Show($form,$Message,'发截图前','OK','Warning')
}
function Update-Status {
    $has=$null -ne $state.Bitmap
    $busy=[bool]$state.Busy
    $scan.Enabled=$has -and !$busy; $clear.Enabled=$has -and !$busy; $manual.Enabled=$has -and !$busy
    $paste.Enabled=!$busy
    $total=$state.Hits.Count
    $masked=@($state.Hits | Where-Object Mask).Count
    $export.Enabled=$masked -gt 0 -and !$state.Dirty -and !$busy
    $export.BackColor=if ($export.Enabled) {[Drawing.Color]::FromArgb(26,78,148)} else {[Drawing.Color]::FromArgb(227,233,240)}
    $preview.Enabled=$masked -gt 0 -and !$busy
    $required.Enabled=!$busy -and @($state.Hits | Where-Object { !$_.Mask -and $_.Level -eq 2 }).Count -gt 0
    $all.Enabled=$total -gt $masked -and !$busy; $none.Enabled=$masked -gt 0 -and !$busy
    $heading.ForeColor=$ink; $status.ForeColor=$muted; $note.ForeColor=$muted
    $rep=$state.Report
    if (!$has) {
        $heading.Text='发送前，先看看画面里还留了什么'
        $note.Text='识别后按风险排序。点击列表或预览选区即可遮挡。'
        $status.Text='仅本地 OCR 与规则分析，不上传，不记录历史。支持 PNG、JPG、BMP、WebP（需系统支持）、GIF 首帧、TIFF 首页。'
    } else {
        $heading.Text=if ($rep) { "$($state.Basis)  ·  必须 $($rep.High)   建议 $($rep.Mid)   可保留 $($rep.Low)" } else { '尚未完成识别' }
        $note.Text=if ($rep -and $rep.High -and $state.Basis -eq '原图') {'高风险 · 建议先遮挡所有「必须遮挡」项，再预检。'} elseif ($rep) { Get-Verdict $rep } else { '请先完成识别。' }
        if ($rep -and $rep.High) { $note.ForeColor=$tones[2] } elseif ($rep -and ($rep.Mid -or !$rep.Lines)) { $note.ForeColor=$tones[1] }
        if ($state.Stale) {
            $note.Text='选区已改变。请点「预检遮挡」或导出后复查。'
            $note.ForeColor=$muted
        }
        if ($state.Dirty) { $note.Text='识别条件已改变。按回车或点「重新识别」更新。'; $note.ForeColor=$tones[1] }
        if ($state.Error) { $heading.Text='没有新的检查结果'; $note.Text='下方选区可能来自上一次检查。'; $note.ForeColor=$muted }
        $read=if ($rep) {"读到约 $($rep.Lines) 行  ·  "} else {''}
        $status.Text=$read+"已选遮挡 $masked 项  ·  "+$state.Note+[Environment]::NewLine+'请核对标题、头像、引用署名和二维码。灰字、碎片和遮挡边缘可能漏检。'
    }
    if ($busy) {
        $heading.Text='正在处理图片'
        $note.Text=''
        $status.Text=$state.Busy
    }
    if (!$busy -and $state.ClipboardNotice) {
        $note.Text=$state.ClipboardNotice
        $note.ForeColor=$tones[1]
    }
    Update-ResultCard
    $list.Invalidate()
    $canvas.Invalidate()
}
function Refresh-List {
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        foreach ($h in $state.Hits) {
            $tag=if ($h.Mask) {'已选遮挡'} elseif ($h.Level -lt 0) {'手动'} else {$levels[$h.Level]}
            $label=if ($h.Mask) { $h.Kind } else { $h.Kind+' '+$h.Text }
            [void]$list.Items.Add("$tag $label  $($h.Reason)")
        }
    } finally { $list.EndUpdate() }
    Update-Status
}
function Set-Mask([int]$Index) {
    if ($Index -lt 0 -or $Index -ge $state.Hits.Count) {return}
    $item=$state.Hits[$Index]; $item.Mask=!$item.Mask
    $state.Stale=$true
    $top=$list.TopIndex
    Refresh-List
    if ($top -ge 0) {$list.TopIndex=$top}
    $list.SelectedIndex=$Index
}
function Current-Language { $languages | Where-Object LanguageTag -eq $languagePicker.SelectedItem | Select-Object -First 1 }
function Current-Words { $keywordInput.Text -split '[,，;\r\n；]+' }
function Use-Report($Report,[string]$Basis,[string]$Description) {
    if ($Basis -eq '原图') { $state.Links=@($Report.Hits | Where-Object Kind -eq '网址') }
    if ($Basis -eq '原图') { $state.QuoteCheck=$Report.QuoteCheck; $state.ChatCheck=$Report.ChatCheck }
    $next=@($Report.Hits)
    $selected=@($state.Hits | Where-Object Mask)
    # Copy to presentation objects: later checkbox changes cannot rewrite a completed report.
    $next=@(foreach ($h in $next) { $h.PSObject.Copy() })
    $reserve=@()
    foreach ($old in $selected) {
        $match=$null
        if ($Basis -eq '原图') { $match=$next | Where-Object { $_.Kind -eq $old.Kind -and $_.Rect -eq $old.Rect } | Select-Object -First 1 }
        if ($match) { $match.Mask=$true } else { $reserve += $old }
    }
    $state.Report=$Report
    $state.Hits=@($next)+@($reserve)
    $state.Stale=$false; $state.Dirty=$false; $state.Error=$false; $state.Failure=''; $state.Busy=''; $state.Basis=$Basis
    $state.Note=$Description
    Refresh-List
    if ($list.Items.Count) {$list.TopIndex=0}
}
function Run-Scan {
    if (!$state.Bitmap) { return }
    $state.ClipboardNotice=''
    Begin-Check '正在本地识别原图，请稍等。'
    try {
        $report=Get-Report $state.Bitmap (Current-Language) (Current-Words) ($scene.SelectedIndex -eq 1) $fine.Checked
        Use-Report $report '原图' '点击预览或列表遮挡；可按空格切换。预检不写文件。'
    } catch {
        $state.Error=$true; $state.Dirty=$true; $state.Busy=''; $state.Failure='检查失败'
        Update-Status
        Show-Error "识别失败。$($_.Exception.Message)"
    } finally { $form.UseWaitCursor=$false }
}
function Load-Image($Bitmap) {
    if ($state.Bitmap) { $state.Bitmap.Dispose() }
    $state.Links=@(); $state.QuoteCheck=$false; $state.ChatCheck=$false
    $state.Bitmap=$Bitmap
    $state.Hits=@(); $state.Report=$null; $state.Drag=$null; $state.Start=$null
    $state.Area=[Drawing.Rectangle]::Empty
    $state.Stale=$false; $state.Dirty=$false; $state.Error=$false; $state.Failure=''; $state.Busy=''; $state.ClipboardNotice=''
    $manual.Checked=$false
    Refresh-List
    $canvas.Refresh()
    if ($Bitmap) { Run-Scan }
}

function Open-Image($Path) {
    Begin-Check '正在打开本机图片，请稍等。'
    try { Load-Image (Read-Pixels $Path) }
    catch {
        $state.Error=$true; $state.Dirty=$true; $state.Busy=''; $state.Failure='无法打开图片'
        Update-Status
        Show-Error "无法打开图片。$($_.Exception.Message)"
    } finally { $form.UseWaitCursor=$false }
}
function Copy-ClipboardPixels([Drawing.Image]$Original) {
    $w=$Original.Width; $h=$Original.Height
    if ($w -gt 16384 -or $h -gt 16384 -or ([long]$w*$h) -gt 40000000) { throw '剪贴板里的图片过大。请先在本机另存成一张较小的图片。' }
    $bitmap=[Drawing.Bitmap]::new($w,$h)
    try {
        $g=[Drawing.Graphics]::FromImage($bitmap)
        try { $g.Clear([Drawing.Color]::White); $g.DrawImageUnscaled($Original,0,0) }
        finally { $g.Dispose() }
        $bitmap
    } catch { $bitmap.Dispose(); throw }
}
function Read-ClipboardItem($Data) {
    if (!$Data) { return $null }
    if ($Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop,$false)) {
        $files=@($Data.GetData([Windows.Forms.DataFormats]::FileDrop,$false))
        if ($files.Count -ne 1) { throw '一次只能粘贴一张图片。请只复制一个文件。' }
        if ($files[0] -isnot [string] -or [IO.Path]::GetExtension($files[0]) -notmatch '^\.(png|jpe?g|webp|bmp|gif|tiff?)$') {
            throw '剪贴板里的文件不是受支持的图片。请复制一张截图或图片文件。'
        }
        return (Read-Pixels $files[0])
    }
    # Some screen capture tools expose lossless image bytes as a registered PNG format.
    if ($Data.GetDataPresent('PNG',$false)) {
        $encoded=$Data.GetData('PNG',$false)
        $payload=$null
        if ($encoded -is [IO.MemoryStream] -and $encoded.Length -le 64MB) { $payload=$encoded.ToArray() }
        elseif ($encoded -is [byte[]] -and $encoded.Length -le 64MB) { $payload=$encoded }
        if ($payload -and $payload.Length -gt 0) {
            $buffer=[IO.MemoryStream]::new([byte[]]$payload,$false)
            try {
                $img=[Drawing.Image]::FromStream($buffer,$true,$true)
                try { return (Copy-ClipboardPixels $img) } finally { $img.Dispose() }
            } finally { $buffer.Dispose() }
        }
    }
    if ($Data.GetDataPresent([Windows.Forms.DataFormats]::Bitmap,$true)) {
        $image=$Data.GetData([Windows.Forms.DataFormats]::Bitmap,$true)
        if ($image -is [Drawing.Image]) {
            try { return (Copy-ClipboardPixels $image) } finally { $image.Dispose() }
        }
    }
    $null
}
function Paste-Image {
    if ($state.Busy) {return}
    $state.ClipboardNotice=''
    try {
        # Production activates the clipboard only after a click or Ctrl+V.
        # Hidden UI tests inject a private DataObject and can never touch Clipboard.
        $data=if ($UiTest) { $state.ClipboardFixture } else { [Windows.Forms.Clipboard]::GetDataObject() }
        $image=Read-ClipboardItem $data
        if (!$image) {
            $state.ClipboardNotice='剪贴板里没有可用的图片。请复制一张截图后再粘贴。'
            Update-Status
            return
        }
        Load-Image $image
    } catch {
        $state.ClipboardNotice = if ($_.Exception -is [Runtime.InteropServices.ExternalException]) {
            '暂时读不到剪贴板，请再试一次。'
        } else { "无法粘贴：$($_.Exception.Message)" }
        Update-Status
    }
}
function Get-PreviewRect($Rect) {
    $area = $state.Area
    $xScale = $area.Width / [double]$state.Bitmap.Width
    $yScale = $area.Height / [double]$state.Bitmap.Height
    [Drawing.RectangleF]::new($area.X+$Rect.X*$xScale,$area.Y+$Rect.Y*$yScale,$Rect.Width*$xScale,$Rect.Height*$yScale)
}
function Get-ImagePoint($Point) {
    $area = $state.Area
    $x = ($Point.X-$area.X)*$state.Bitmap.Width/[double]$area.Width
    $y = ($Point.Y-$area.Y)*$state.Bitmap.Height/[double]$area.Height
    [Drawing.PointF]::new([Math]::Max(0,[Math]::Min($state.Bitmap.Width,$x)),[Math]::Max(0,[Math]::Min($state.Bitmap.Height,$y)))
}
function Get-DragRect($First,$Last) {
    [Drawing.Rectangle]::FromLTRB(
        [Math]::Floor([Math]::Min($First.X,$Last.X)),[Math]::Floor([Math]::Min($First.Y,$Last.Y)),
        [Math]::Ceiling([Math]::Max($First.X,$Last.X)),[Math]::Ceiling([Math]::Max($First.Y,$Last.Y)))
}
$canvas.Add_Paint({
    param($sender,$event)
    $g = $event.Graphics
    if (!$state.Bitmap) {
        $format = [Drawing.StringFormat]::new()
        try {
            $format.Alignment = 'Center'
            $format.LineAlignment = 'Center'
            $g.DrawString("拖入截图，或按 Ctrl+V 粘贴"+[Environment]::NewLine+"也可以用「虚构示例」试用",$form.Font,[Drawing.Brushes]::MidnightBlue,[Drawing.RectangleF]::new(0,0,$canvas.Width,$canvas.Height),$format)
        } finally { $format.Dispose() }
        return
    }
    $scale = [Math]::Min([Math]::Max(1,$canvas.Width-24)/[double]$state.Bitmap.Width,[Math]::Max(1,$canvas.Height-24)/[double]$state.Bitmap.Height)
    $width = [Math]::Max(1,[int]($state.Bitmap.Width*$scale))
    $height = [Math]::Max(1,[int]($state.Bitmap.Height*$scale))
    $state.Area = [Drawing.Rectangle]::new(($canvas.Width-$width)/2,($canvas.Height-$height)/2,$width,$height)
    $g.FillRectangle([Drawing.Brushes]::White,$state.Area)
    $g.DrawImage($state.Bitmap,$state.Area)
    $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(38,109,223),2)
    try {
        foreach ($hit in $state.Hits) {
            if ($hit.Mask) { foreach ($part in (Get-Parts $hit)) { $g.FillRectangle([Drawing.Brushes]::Black,(Get-PreviewRect $part)) } }
        }
        for ($n=0; $n -lt $state.Hits.Count; $n++) {
            $hit=$state.Hits[$n]
            if ($hit.Mask) {continue}
            foreach ($part in (Get-Parts $hit)) {
            $rect=Get-PreviewRect $part
            $pen.Color=if ($hit.Level -lt 0) {$ink} else {$tones[$hit.Level]}
            $pen.Width=if ($n -eq $list.SelectedIndex) {3} elseif ($hit.Level -eq 0) {1} else {2}
            $g.DrawRectangle($pen,$rect.X,$rect.Y,$rect.Width,$rect.Height)
            }
        }
        if ($state.Drag) { $g.FillRectangle([Drawing.Brushes]::Black,(Get-PreviewRect $state.Drag)) }
    } finally { $pen.Dispose() }
})
$canvas.Add_Resize({ $canvas.Invalidate() })
$canvas.Add_MouseDown({
    param($sender,$event)
    if ($event.Button -ne 'Left' -or !$state.Area.Contains($event.Location)) { return }
    if ($manual.Checked) {
        $state.Start = Get-ImagePoint $event.Location
        if (!$UiTest) { $canvas.Capture = $true }
        return
    }
    $point = Get-ImagePoint $event.Location
    $target = -1
    $smallest = [double]::PositiveInfinity
    for ($i=0;$i -lt $state.Hits.Count;$i++) {
        foreach ($rect in (Get-Parts $state.Hits[$i])) {
        $area = $rect.Width*$rect.Height
        if ($rect.Contains([int]$point.X,[int]$point.Y) -and $area -le $smallest) { $target=$i; $smallest=$area }
        }
    }
    if ($target -ge 0) { Set-Mask $target }
})
$canvas.Add_MouseMove({
    param($sender,$event)
    if ($null -eq $state.Start) { return }
    $state.Drag = Get-DragRect $state.Start (Get-ImagePoint $event.Location)
    $canvas.Invalidate()
})
$canvas.Add_MouseUp({
    if ($null -eq $state.Start) { return }
    $rect = $state.Drag
    $state.Start = $null
    $state.Drag = $null
    if (!$UiTest) { $canvas.Capture = $false }
    if ($rect -and $rect.Width -gt 1 -and $rect.Height -gt 1) {
        $state.Hits += [pscustomobject]@{ Kind='手动'; Text='自选区域'; Rect=$rect; Mask=$true; Level=-1; Reason='手动选取的区域会用不透明黑色覆盖。' }
        $state.Stale=$true
        Refresh-List
        $list.SelectedIndex = $state.Hits.Count-1
    } else { $canvas.Invalidate() }
})
$manual.Add_CheckedChanged({ $canvas.Cursor = if ($manual.Checked) { [Windows.Forms.Cursors]::Cross } else { [Windows.Forms.Cursors]::Default } })

$list.Add_MouseClick({
    param($sender,$e)
    if ($e.Button -eq 'Left') {Set-Mask ($list.IndexFromPoint($e.Location))}
})
$list.Add_SelectedIndexChanged({ $canvas.Invalidate() })
$list.Add_KeyDown({ param($sender,$e) if ($e.KeyCode -eq 'Space') { $e.SuppressKeyPress=$true; Set-Mask $list.SelectedIndex } })
$required.Add_Click({ foreach ($h in $state.Hits) { if ($h.Level -eq 2) {$h.Mask=$true} }; $state.Stale=$true; Refresh-List })
$all.Add_Click({ foreach ($h in $state.Hits) { $h.Mask=$true }; $state.Stale=$true; Refresh-List })
$none.Add_Click({ foreach ($h in $state.Hits) { $h.Mask=$false }; $state.Stale=$true; Refresh-List })
$clear.Add_Click({ Load-Image $null; $keywordInput.Clear() })
$scene.Add_SelectedIndexChanged({ Run-Scan })
$languagePicker.Add_SelectedIndexChanged({ Run-Scan })
$fine.Add_CheckedChanged({ Run-Scan })
$keywordInput.Add_TextChanged({ if ($state.Bitmap) { $state.Dirty=$true; Update-Status } })
$paste.Add_Click({ Paste-Image })
$form.Add_RequestImagePaste({ Paste-Image })
$scan.Add_Click({ Run-Scan })
$keywordInput.Add_KeyDown({ param($sender,$event) if ($event.KeyCode -eq 'Enter') { $event.SuppressKeyPress=$true; Run-Scan } })
$demoButton.Add_Click({
    if (!$keywordInput.Text.Trim()) { $keywordInput.Text = 'Amber Lantern, 琥珀灯塔' }
    Load-Image (New-Demo (Current-Language))
})
$open.Add_Click({
    $dialog = [Windows.Forms.OpenFileDialog]::new()
    try {
        $dialog.Filter = '图片|*.png;*.jpg;*.jpeg;*.bmp;*.webp;*.gif;*.tif;*.tiff|所有文件|*.*'
        if ($dialog.ShowDialog($form) -eq 'OK') { Open-Image $dialog.FileName }
    } finally { $dialog.Dispose() }
})
$dragEnter = {
    param($sender,$event)
    if ($event.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) {
        $files = @($event.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
        if ($files.Count -eq 1) { $event.Effect='Copy' }
    }
}
$dragDrop = {
    param($sender,$event)
    $files = @($event.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
    if ($files.Count -eq 1) { Open-Image $files[0] }
}
$form.Add_DragEnter($dragEnter)
$form.Add_DragDrop($dragDrop)
$canvas.Add_DragEnter($dragEnter)
$canvas.Add_DragDrop($dragDrop)

function Review-Pixels([string]$Path) {
    $phase=if ($Path) {'正在保存并重新读取 PNG 副本。'} else {'正在识别遮挡后的像素，不会写入文件。'}
    Begin-Check $phase
    $written=$false; $temp=$null
    try {
        $chosen=Current-Language
        $keys=@(Current-Words)
        $isTeam=($scene.SelectedIndex -eq 1)
        if ($Path) {
            Write-Copy $state.Bitmap $state.Hits $Path
            $written=$true
            $report=Read-CopyReport $Path $chosen $keys $isTeam $fine.Checked
            Use-Report $report '副本复查' '已重新读取导出文件。剩余项排在前面，补遮后请另存一份。'
            if (!$UiTest) {
                $icon=if ($report.High -or !$report.Lines) {'Warning'} else {'Information'}
                $lineBreak=[Environment]::NewLine
                $msg='已导出并重新识别：'+[IO.Path]::GetFileName($Path)+$lineBreak+$lineBreak+
                    "必须遮挡 $($report.High) 项    建议遮挡 $($report.Mid) 项    可保留 $($report.Low) 项"+$lineBreak+
                    (Get-Verdict $report)+$lineBreak+$lineBreak+'右侧显示本次复查结果。继续补遮后请另存新文件，旧副本不会自动更新。'
                [void][Windows.Forms.MessageBox]::Show($form,$msg,'副本复查','OK',$icon)
            }
        } else {
            $temp=New-Redaction $state.Bitmap $state.Hits
            $report=Get-Report $temp $chosen $keys $isTeam $fine.Checked
            Use-Report $report '遮挡预检' '仅在内存中检查，尚未写入文件。可先补遮再导出。'
        }
    } catch {
        $state.Error=$true; $state.Dirty=$true; $state.Busy=''
        $state.Failure=if ($written) {'副本已保存，但复查失败'} elseif ($Path) {'导出失败'} else {'预检失败'}
        Update-Status
        $prefix=if ($written) {'已写出副本，但未完成复查。请勿直接发送。'} elseif ($Path) {'导出失败，未完成复查。'} else {'预检失败。'}
        Show-Error ($prefix+$_.Exception.Message)
    } finally {
        if ($temp) { $temp.Dispose() }
        $form.UseWaitCursor=$false
    }
}
$preview.Add_Click({ Review-Pixels '' })
$export.Add_Click({
    if ($state.Dirty) { Run-Scan; return }
    if (@($state.Hits | Where-Object { $_.Level -eq 2 -and !$_.Mask }).Count) {
        $confirmation=[Windows.Forms.MessageBox]::Show($form,'还有未勾选的高风险项。建议先点「预检遮挡」，手动画框可能已经盖住。仍要先保存并复查吗？','可能留有高风险内容','YesNo','Warning','Button2')
        if ($confirmation -ne 'Yes') { return }
    }
    $dialog=[Windows.Forms.SaveFileDialog]::new()
    try {
        $dialog.Filter='PNG 图片|*.png'; $dialog.DefaultExt='png'
        $dialog.OverwritePrompt=$false
        $dialog.FileName='截图-遮挡.png'
        if ($dialog.ShowDialog($form) -ne 'OK') { return }
        if ([IO.File]::Exists($dialog.FileName)) { Show-Error '这个文件名已存在。请选择一个新文件名。'; return }
        Review-Pixels $dialog.FileName
    } finally { $dialog.Dispose() }
})
$form.Add_FormClosed({ if ($state.Bitmap) { $state.Bitmap.Dispose() }; $reasonFont.Dispose(); $heavy.Dispose(); $resultTitle.Font.Dispose(); $pasteTip.Dispose() })
Update-Status

if ($UiTest) {
    # Do not bring a window onto the user's desktop or capture their screen.
    $form.StartPosition='Manual'; $form.Location=[Drawing.Point]::new(-29000,-29000)
    $form.ShowInTaskbar=$false; $form.Opacity=0
    $form.Show()
    $testPath=Join-Path ([IO.Path]::GetTempPath()) ('pc-ui-'+[guid]::NewGuid().ToString('N')+'.png')
    try {
        [Windows.Forms.Application]::DoEvents()
        $demoButton.PerformClick()
        $canvas.Refresh(); $list.Refresh()
        if ($list.Items.Count -lt 5 -or $state.Area.IsEmpty -or !$state.Report.High) { throw 'Preview or results did not load' }
        if ($state.Hits | Where-Object { !$_.Reason }) { throw 'A reason was missing' }
        $publicCount=$state.Report.High
        $scene.SelectedIndex=1
        if ($state.Report.High -ge $publicCount) { throw 'Audience switch failed' }
        $scene.SelectedIndex=0
        $hit = Get-PreviewRect $state.Hits[0].Rect
        $invokeMouse = [Windows.Forms.Control].GetMethod('OnMouseDown',[Reflection.BindingFlags]'Instance, NonPublic')
        $invokeMouse.Invoke($canvas,@([Windows.Forms.MouseEventArgs]::new('Left',1,[int]($hit.X+$hit.Width/2),[int]($hit.Y+$hit.Height/2),0)))
        if (!$export.Enabled -or !$state.Hits[0].Mask -or $state.Report.Hits[0].Mask) { throw 'Preview click or report snapshot failed' }
        $none.PerformClick()
        if ($export.Enabled) { throw 'Clear selection failed' }
        $manual.Checked=$true; $x=$state.Area.Left+3; $y=$state.Area.Top+3
        foreach ($eventName in @('OnMouseDown','OnMouseMove','OnMouseUp')) {
            $method=[Windows.Forms.Control].GetMethod($eventName,[Reflection.BindingFlags]'Instance, NonPublic')
            $method.Invoke($canvas,@([Windows.Forms.MouseEventArgs]::new('Left',1,$x,$y,0)))
            $x+=15; $y+=15
        }
        if (!$export.Enabled -or $state.Hits[-1].Kind -ne '手动') { throw 'Manual mask failed' }
        $keywordInput.Text+=', BlueStar'
        if ($export.Enabled -or !$state.Dirty) { throw 'Stale rule set not guarded' }
        $scan.PerformClick()
        if (!($state.Hits | Where-Object { $_.Kind -eq '手动' -and $_.Mask })) { throw 'Rescan lost the manual mask' }
        $preview.PerformClick()
        if ($state.Basis -ne '遮挡预检' -or !$state.Report.High) { throw 'Masked preview failed' }
        $required.PerformClick()
        if ($state.Hits | Where-Object { $_.Level -eq 2 -and !$_.Mask }) { throw 'Mask required failed' }
        Review-Pixels $testPath
        if (!$state.Report.Lines -or $state.Report.High -or $state.Basis -ne '副本复查' -or ![IO.File]::Exists($testPath)) {throw 'Export review failed'}
        $all.PerformClick()
        if ($state.Hits | Where-Object { !$_.Mask }) { throw 'Select all failed' }
        $clear.PerformClick()
        if ($state.Bitmap -or $state.Hits.Count -or $keywordInput.Text -or $export.Enabled) {throw 'Clear image failed'}
        if (!$resultCard.Visible -or $resultTitle.Text -ne '尚未开始检查') { throw 'Missing initial card' }
        Begin-Check 'Testing a synthetic progress state'
        if (!$resultCard.Visible -or $resultTitle.Text -ne '正在检查…' -or $resultText.Text -ne $state.Busy) { throw 'Missing loading card' }
        $plain=[Drawing.Bitmap]::new(700,165)
        $draw=[Drawing.Graphics]::FromImage($plain)
        $mockFont=[Drawing.Font]::new('Segoe UI',26)
        try {
            $draw.Clear([Drawing.Color]::White)
            $draw.DrawString('A quiet summer morning',$mockFont,[Drawing.Brushes]::Black,20,30)
        } finally { $mockFont.Dispose(); $draw.Dispose() }
        Load-Image $plain
        if (!$state.Report.Lines -or $list.Items.Count -or !$resultCard.Visible -or $resultTitle.Text -ne '检查完成，未发现明显隐私风险') { throw 'Neutral text was not reported as checked and clear' }
        $state.Hits+= [pscustomobject]@{Kind='手动';Text='自选区域';Rect=[Drawing.Rectangle]::new(4,4,10,10);Mask=$true;Level=-1;Reason='Test mask'}
        Refresh-List
        $preview.PerformClick()
        if (!$state.Report.Lines -or $state.Basis -ne '遮挡预检' -or !$resultCard.Visible -or $resultTitle.Text -ne '预检完成，未发现明显残留风险') {throw 'Missing clear preview state'}
        if ([IO.File]::Exists($testPath)) {[IO.File]::Delete($testPath)}
        Review-Pixels $testPath
        if (!$state.Report.Lines -or $state.Basis -ne '副本复查' -or !$resultCard.Visible -or $resultTitle.Text -ne '复查完成，未发现明显残留风险') {throw 'Missing clear export state'}
        Load-Image ([Drawing.Bitmap]::new(420,150))
        if ($state.Report.Lines -or !$resultCard.Visible -or $resultTitle.Text -ne '检查完成，未识别到文字') {throw 'Blank image looked safe'}
        $failed=$false
        try { Open-Image (Join-Path ([IO.Path]::GetTempPath()) ('missing-'+[guid]::NewGuid().ToString('N')+'.png')) } catch { $failed=$true }
        if (!$failed -or !$state.Error -or !$resultCard.Visible -or $resultTitle.Text -ne '无法打开图片') {throw 'Unreadable file did not show a failure'}
        $clear.PerformClick()
        if (!$resultCard.Visible -or $resultTitle.Text -ne '尚未开始检查') {throw 'Clear did not restore initial state'}
        # Exercise the same action/button and dispatch as production with isolated in-memory data.
        if (!$paste.Enabled) { throw 'Visible paste button is unavailable' }
        $state.ClipboardFixture=[Windows.Forms.DataObject]::new()
        $state.ClipboardFixture.SetText('Synthetic clipboard text')
        $hold=$state.Bitmap
        $paste.PerformClick()
        if (!$note.Text.Contains('剪贴板里没有可用的图片') -or ![object]::ReferenceEquals($state.Bitmap,$hold)) { throw 'Text clipboard state did not preserve the current view' }
        $v=[Windows.Forms.Keys]::Control -bor [Windows.Forms.Keys]::V
        if ($form.DispatchImagePaste($v,$keywordInput,$true) -or $form.DispatchImagePaste($v,$canvas,$false)) { throw 'Text input or an inactive window was intercepted' }
        $alternate=$v -bor [Windows.Forms.Keys]::Shift
        if ($form.DispatchImagePaste($alternate,$canvas,$true)) { throw 'Ctrl+Shift+V was intercepted' }
        $clip=New-Demo (Current-Language)
        $state.ClipboardFixture=[Windows.Forms.DataObject]::new()
        $state.ClipboardFixture.SetData([Windows.Forms.DataFormats]::Bitmap,$clip)
        if (!$form.DispatchImagePaste($v,$canvas,$true) -or !$state.Report.High -or [object]::ReferenceEquals($state.Bitmap,$hold) -or $state.ClipboardNotice) { throw 'Ctrl+V bitmap paste failed' }
        $encoded=[IO.MemoryStream]::new()
        try {
            $state.Bitmap.Save($encoded,[Drawing.Imaging.ImageFormat]::Png)
            $state.ClipboardFixture=[Windows.Forms.DataObject]::new()
            $state.ClipboardFixture.SetData('PNG',$encoded)
            $paste.PerformClick()
            if (!$state.Report.High -or $state.ClipboardNotice) { throw 'Direct PNG clipboard paste failed' }
        } finally { $encoded.Dispose() }
        $state.ClipboardFixture=[Windows.Forms.DataObject]::new()
        $state.ClipboardFixture.SetData([Windows.Forms.DataFormats]::FileDrop,[string[]]@($testPath))
        $paste.PerformClick()
        if ($state.ClipboardNotice -or $state.Basis -ne '原图' -or !$state.Report.Lines -or $state.Report.High) { throw 'Copied local image file did not open' }
        $state.ClipboardFixture=[Windows.Forms.DataObject]::new()
        $state.ClipboardFixture.SetData([Windows.Forms.DataFormats]::FileDrop,[string[]]@($testPath,[IO.Path]::ChangeExtension($testPath,'.txt')))
        $paste.PerformClick()
        if (!$state.ClipboardNotice.Contains('一次只能粘贴一张图片') -or !$state.Bitmap) { throw 'Multiple-file clipboard could damage current state' }
        $state.ClipboardFixture=$null
        $clear.PerformClick()
        Write-Host 'PASS isolated clipboard: text notice and current view, Ctrl+V bitmap, direct PNG, one copied PNG file, multiple-file notice, text input and inactive-window passthrough'
        Write-Host 'PASS UI: hidden form, demo, audience, click/drag, stale guard, verified export, clear; side panel idle/busy/no hits/preview no residual/reopened export no residual/no text/read error'
    } finally {
        $form.Close(); $form.Dispose()
        if ([IO.File]::Exists($testPath)) {[IO.File]::Delete($testPath)}
    }
    return
}
[void]$form.ShowDialog()
$form.Dispose()
