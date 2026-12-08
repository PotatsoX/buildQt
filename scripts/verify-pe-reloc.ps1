<#
.SYNOPSIS
  校验 PE 镜像的 BASERELOC 数据目录长度与实际重定位块长度一致。

.DESCRIPTION
  MSVC 的 Debug 配置默认 /INCREMENTAL，增量链接会让 .reloc 节的 VirtualSize 大于
  实际块长度（尾部是零填充），但数据目录 Size 仍是精确值，加载器只走真实块，正常。

  而 GNU strip 处理 MSVC 镜像时会把数据目录 Size 改写成节的 VirtualSize：
  Debug 的 Size 于是包含了零填充，加载器继续把填充当重定位块解析，
  走出镜像后触发访问违例（LoadLibrary 返回 998，进程在入口前 0xc0000005）。

  本脚本按块游走并与目录 Size 比对：只有“剩余字节 >= 8（一个块头）”才判定为损坏，
  因为加载器在剩余不足一个块头时会停止解析，尾部对齐填充是无害的。

.PARAMETER Root
  要扫描的目录（通常是安装前缀）。

.PARAMETER Filter
  文件名过滤，默认 *.dll。

.PARAMETER NoRecurse
  只扫顶层，不递归。
#>
param(
    [Parameter(Mandatory)][string]$Root,
    [string]$Filter = '*.dll',
    [switch]$NoRecurse
)

$ErrorActionPreference = 'Stop'

function Read-PeReloc {
    param([string]$Path)

    $fs = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        $br = [System.IO.BinaryReader]::new($fs)
        if ($fs.Length -lt 0x40) { throw '文件太小，不是 PE' }
        $fs.Position = 0x3c
        $peOff = $br.ReadInt32()
        if ($peOff -le 0 -or ($peOff + 24) -gt $fs.Length) { throw 'e_lfanew 越界' }
        $fs.Position = $peOff
        if ($br.ReadUInt32() -ne 0x00004550) { throw '缺少 PE 签名' }

        $fs.Position = $peOff + 6
        $numSec = $br.ReadUInt16()
        $fs.Position = $peOff + 20
        $optSize = $br.ReadUInt16()
        $optOff = $peOff + 24
        $fs.Position = $optOff
        $magic = $br.ReadUInt16()
        if ($magic -ne 0x20b -and $magic -ne 0x10b) { throw ('未知的可选头 magic: 0x{0:x}' -f $magic) }
        $ddOff = if ($magic -eq 0x20b) { $optOff + 112 } else { $optOff + 96 }

        # DataDirectory[5] = IMAGE_DIRECTORY_ENTRY_BASERELOC
        $fs.Position = $ddOff + 5 * 8
        $relocRva = $br.ReadUInt32()
        $relocSize = $br.ReadUInt32()

        $sections = @()
        $secOff = $optOff + $optSize
        for ($i = 0; $i -lt $numSec; $i++) {
            $fs.Position = $secOff + $i * 40
            $name = [System.Text.Encoding]::ASCII.GetString($br.ReadBytes(8)).TrimEnd([char]0)
            $vsize = $br.ReadUInt32()
            $va = $br.ReadUInt32()
            $rawSize = $br.ReadUInt32()
            $rawPtr = $br.ReadUInt32()
            $sections += [pscustomobject]@{
                Name = $name; VirtualSize = $vsize; VirtualAddress = $va
                RawSize = $rawSize; RawPtr = $rawPtr
            }
        }

        if ($relocRva -eq 0 -or $relocSize -eq 0) {
            return [pscustomobject]@{ Ok = $true; DirSize = 0; Walked = 0; Blocks = 0; Note = '无重定位目录' }
        }

        $sec = $sections | Where-Object {
            $relocRva -ge $_.VirtualAddress -and
            $relocRva -lt ($_.VirtualAddress + [Math]::Max($_.VirtualSize, $_.RawSize))
        } | Select-Object -First 1
        if (-not $sec) { throw ('重定位目录 RVA 0x{0:x} 不在任何节内' -f $relocRva) }

        $fileOff = [int64]$sec.RawPtr + ($relocRva - $sec.VirtualAddress)
        $walked = 0
        $blocks = 0
        while ($walked + 8 -le $relocSize) {
            if ($fileOff + $walked + 8 -gt $fs.Length) { break }
            $fs.Position = $fileOff + $walked
            $null = $br.ReadUInt32()          # VirtualAddress
            $blockSize = $br.ReadUInt32()     # SizeOfBlock
            if ($blockSize -lt 8) { break }   # 零填充或非法块头：真实块到此为止
            $blocks++
            $walked += $blockSize
            if ($walked -gt $relocSize) { break }
        }

        # 加载器只在剩余字节 >= 一个块头（8 字节）时才继续解析，
        # 所以不足 8 字节的尾部对齐填充是无害的（MinGW 产物常见）。
        $remaining = $relocSize - $walked
        return [pscustomobject]@{
            Ok = ($remaining -ge 0 -and $remaining -lt 8)
            DirSize = $relocSize; Walked = $walked
            Blocks = $blocks; Note = ''
        }
    } finally {
        $fs.Dispose()
    }
}

$recurse = -not $NoRecurse
if (-not (Test-Path -LiteralPath $Root)) { throw "目录不存在: $Root" }
$files = @(Get-ChildItem -LiteralPath $Root -Filter $Filter -File -Recurse:$recurse -ErrorAction SilentlyContinue)
if ($files.Count -eq 0) {
    Write-Warning "在 $Root 下未找到 $Filter，跳过重定位校验"
    return
}

$scanned = 0
$bad = @()
foreach ($f in $files) {
    try {
        $r = Read-PeReloc -Path $f.FullName
    } catch {
        Write-Warning "跳过 $($f.FullName): $($_.Exception.Message)"
        continue
    }
    $scanned++
    if (-not $r.Ok) {
        $bad += [pscustomobject]@{
            File     = $f.FullName.Substring($Root.Length).TrimStart('\')
            DirSize  = '0x{0:x}' -f $r.DirSize
            Walked   = '0x{0:x}' -f $r.Walked
            Padding  = $r.DirSize - $r.Walked
        }
    }
}

Write-Output "重定位校验: 扫描 $scanned 个 $Filter，异常 $($bad.Count) 个"
if ($bad.Count -gt 0) {
    $bad | Sort-Object Padding -Descending | Format-Table -AutoSize | Out-String | Write-Output
    throw @"
$($bad.Count) 个 PE 镜像的 BASERELOC 目录长度与实际重定位块不一致。
典型原因：GNU strip 被作用在 MSVC 产物上（把目录 Size 改成了 .reloc 节的 VirtualSize，
Debug 增量链接下该节含零填充），加载器会走进填充区并以 998/0xc0000005 失败。
请检查 install 步骤是否对 MSVC 目标误用了 --strip，或缓存中是否残留了损坏的前缀。
"@
}
Write-Output 'BASERELOC 目录长度与实际重定位块一致'
