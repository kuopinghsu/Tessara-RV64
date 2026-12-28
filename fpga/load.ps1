# Loads a program over the UART with the boot program of the FPGA system, starts it, and connects the terminal with it until
# Ctrl-] is pressed.  For Windows PowerShell and PowerShell 7; the commands are described in boot/boot.c.
param(
  [Parameter(Mandatory)][string]$Port,       # COM5, or /dev/ttyUSB0
  [Parameter(Mandatory)][string]$Program,    # ELF or binary
  [string]$Addr = '0x80000000',              # of a binary
  [string]$A1 = '0',                         # second argument of the program
  [int]$Baud = 115200
)
$ErrorActionPreference = 'Stop'
$file = [IO.File]::ReadAllBytes((Resolve-Path $Program))
$parts = @(); $entry = [uint64]$Addr
if ($file.Length -gt 64 -and [BitConverter]::ToUInt32($file, 0) -eq 0x464c457f) {
  $entry = [BitConverter]::ToUInt64($file, 24)
  $ph = [int][BitConverter]::ToUInt64($file, 32); $size = [BitConverter]::ToUInt16($file, 54)
  for ($i = 0; $i -lt [BitConverter]::ToUInt16($file, 56); $i++) {
    $p = $ph + $i * $size
    if ([BitConverter]::ToUInt32($file, $p) -ne 1) { continue }
    $off = [int][BitConverter]::ToUInt64($file, $p + 8)
    $parts += , @([BitConverter]::ToUInt64($file, $p + 24), $off, [int][BitConverter]::ToUInt64($file, $p + 32), [BitConverter]::ToUInt64($file, $p + 40))
  }
} else { $parts += , @($entry, 0, $file.Length, [uint64]$file.Length) }

$s = New-Object System.IO.Ports.SerialPort $Port, $Baud, 'None', 8, 'One'
$s.ReadTimeout = 10000; $s.WriteTimeout = 60000; $s.NewLine = "`n"
$s.Open()
try {
  # the answer that begins with K
  function Wait-Answer { do { $l = $s.ReadLine().Trim(); if ($l -match 'timeout') { throw 'the boot program has not got all bytes' } } until ($l -cmatch '^K'); $l }
  function Send-Bytes([byte[]]$b) { $s.Write($b, 0, $b.Length) }
  $s.DiscardInBuffer()
  $s.Write("`r")
  try { do { $l = $s.ReadLine() } until ($l -match 'waiting for a program') }
  catch [TimeoutException] { throw "no answer from the boot program at $Port.  Is another program running?  make prog starts the boot program again" }
  foreach ($p in $parts) {
    $a, $off, $n, $m = $p
    for ($i = 0; $i -lt $n; $i += 4096) {
      $k = [Math]::Min(4096, $n - $i)
      $d = New-Object byte[] $k; [Array]::Copy($file, $off + $i, $d, 0, $k)
      [uint32]$s1 = 1; [uint32]$s2 = 0
      foreach ($x in $d) { $s1 = ($s1 + $x) -band 0xffff; $s2 = ($s2 + $s1) -band 0xffff }
      Send-Bytes ([byte[]]@([byte][char]'L') + [BitConverter]::GetBytes([uint64]($a + $i)) + [BitConverter]::GetBytes([uint32]$k) + $d)
      $r = Wait-Answer
      if ($r -ne ('K{0:x4}{1:x4}' -f $s2, $s1)) { throw "wrong check value at $('{0:x}' -f ($a + $i)): $r" }
      Write-Host -NoNewline "`r== $($i + $k) of $n bytes"
    }
    if ($m -gt $n) { Send-Bytes ([byte[]]@([byte][char]'Z') + [BitConverter]::GetBytes([uint64]($a + $n)) + [BitConverter]::GetBytes([uint64]($m - $n))); [void](Wait-Answer) }
  }
  Write-Host "`r== start at $('{0:x}' -f $entry); end with Ctrl-]"
  Send-Bytes ([byte[]]@([byte][char]'G') + [BitConverter]::GetBytes([uint64]$entry) + [BitConverter]::GetBytes([uint64]$A1))
  [void](Wait-Answer)
  $keys = -not [Console]::IsInputRedirected            # without a keyboard only show the output
  if ($keys) { [Console]::TreatControlCAsInput = $true }
  while ($true) {
    if ($s.BytesToRead) { Write-Host -NoNewline $s.ReadExisting(); continue }
    if ($keys -and [Console]::KeyAvailable) {
      $c = [Console]::ReadKey($true).KeyChar
      if ([int]$c -eq 0x1d) { break }
      if ([int]$c) { $s.Write([string]$c) }
    } else { Start-Sleep -Milliseconds 5 }
  }
} finally { if ($keys) { [Console]::TreatControlCAsInput = $false }; $s.Close(); Write-Host }
