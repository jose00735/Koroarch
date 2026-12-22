# Helper functions shared by Install-ArchDualBoot.ps1. Pure .NET, no Windows calls, so they can be tested anywhere.

function Join-Bytes { param([object[]]$Parts)
    $ms = New-Object System.IO.MemoryStream
    foreach ($p in $Parts) { $b = [byte[]]$p; $ms.Write($b, 0, $b.Length) }
    return ,$ms.ToArray()
}

# --- Minimal DER encoder -----------------------------------------------------
function New-Der { param([byte]$Tag, [byte[]]$Body)
    if ($null -eq $Body) { $Body = [byte[]]@() }
    $n = $Body.Length
    if ($n -lt 128) { $len = [byte[]]@($n) }
    else {
        $l = New-Object System.Collections.Generic.List[byte]
        while ($n -gt 0) { $l.Insert(0, [byte]($n -band 255)); $n = $n -shr 8 }
        $l.Insert(0, [byte](128 -bor $l.Count)); $len = $l.ToArray()
    }
    return ,(Join-Bytes @([byte[]]@($Tag), $len, $Body))
}
function New-DerOid { param([string]$Oid)
    $v = $Oid.Split('.') | ForEach-Object { [int64]$_ }
    $out = New-Object System.Collections.Generic.List[byte]
    $out.Add([byte](40 * $v[0] + $v[1]))
    for ($i = 2; $i -lt $v.Count; $i++) {
        $n = $v[$i]; $t = New-Object System.Collections.Generic.List[byte]
        $t.Add([byte]($n -band 127)); $n = $n -shr 7
        while ($n -gt 0) { $t.Insert(0, [byte](($n -band 127) -bor 128)); $n = $n -shr 7 }
        $out.AddRange($t)
    }
    return ,(New-Der 0x06 $out.ToArray())
}
function New-DerSeq { param([object[]]$Parts) return ,(New-Der 0x30 (Join-Bytes $Parts)) }

# --- Machine Owner Key -------------------------------------------------------
function New-OwnerKey { param([string]$Name)
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider 2048
    $rsa.PersistKeyInCsp = $false
    $sha = [System.Security.Cryptography.HashAlgorithmName]::SHA256
    $req = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest("CN=$Name", $rsa, $sha, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension($false, $false, 0, $true)))
    $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509KeyUsageExtension([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature, $true)))
    $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension($req.PublicKey, $false)))
    $now = [DateTimeOffset]::UtcNow
    $serialBe = New-Object byte[] 16
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($serialBe)
    $serialBe[0] = [byte](($serialBe[0] -band 0x3F) -bor 0x40)
    $gen = [System.Security.Cryptography.X509Certificates.X509SignatureGenerator]::CreateForRSA($rsa, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $cert = $req.Create($req.SubjectName, $gen, $now.AddDays(-2), $now.AddYears(20), $serialBe)
    return @{ Rsa = $rsa; Der = [byte[]]$cert.RawData; IssuerDer = [byte[]]$cert.IssuerName.RawData; SerialLe = [byte[]]$cert.GetSerialNumber() }
}
function New-DerUInt { param([byte[]]$Be)
    $i = 0; while ($i -lt $Be.Length - 1 -and $Be[$i] -eq 0) { $i++ }
    $b = [byte[]]$Be[$i..($Be.Length - 1)]
    if ($b[0] -band 128) { $b = Join-Bytes @([byte[]]@(0), $b) }
    return ,(New-Der 0x02 $b)
}
function ConvertTo-Pem { param([string]$Label, [byte[]]$Der)
    $b64 = [Convert]::ToBase64String($Der); $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("-----BEGIN $Label-----`n")
    for ($i = 0; $i -lt $b64.Length; $i += 64) { [void]$sb.Append($b64.Substring($i, [Math]::Min(64, $b64.Length - $i)) + "`n") }
    [void]$sb.Append("-----END $Label-----`n"); return $sb.ToString()
}
function Get-RsaPrivatePem { param($Rsa)
    $p = $Rsa.ExportParameters($true)
    $der = New-DerSeq @((New-DerUInt ([byte[]]@(0))), (New-DerUInt $p.Modulus), (New-DerUInt $p.Exponent), (New-DerUInt $p.D),
        (New-DerUInt $p.P), (New-DerUInt $p.Q), (New-DerUInt $p.DP), (New-DerUInt $p.DQ), (New-DerUInt $p.InverseQ))
    return ConvertTo-Pem 'RSA PRIVATE KEY' $der
}

# --- Authenticode signature for an EFI file (unsigned PE32+ in, signed PE32+ out) ---
function Add-EfiSignature { param([string]$InFile, [string]$OutFile, $Key)
    $pe = [System.IO.File]::ReadAllBytes($InFile)
    $lfanew = [BitConverter]::ToInt32($pe, 0x3C)
    if ($pe[0] -ne 0x4D -or $pe[1] -ne 0x5A -or [BitConverter]::ToUInt32($pe, $lfanew) -ne 0x4550) { throw "$InFile is not an EFI program." }
    $opt = $lfanew + 24
    if ([BitConverter]::ToUInt16($pe, $opt) -ne 0x20B) { throw "$InFile is not a 64-bit EFI program." }
    $sumOff = $opt + 64; $secDir = $opt + 112 + 4 * 8
    $certOff = [BitConverter]::ToUInt32($pe, $secDir)
    if ($certOff -ne 0) {   # drop any earlier signature
        $cut = New-Object byte[] ([int]$certOff); [Array]::Copy($pe, $cut, [int]$certOff); $pe = $cut
    }
    [Array]::Clear($pe, $secDir, 8)
    $pad = (8 - ($pe.Length % 8)) % 8
    if ($pad) { $pe = Join-Bytes @($pe, (New-Object byte[] $pad)) }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    $e = New-Object byte[] 0
    [void]$sha.TransformBlock($pe, 0, $sumOff, $null, 0)
    [void]$sha.TransformBlock($pe, $sumOff + 4, $secDir - $sumOff - 4, $null, 0)
    [void]$sha.TransformBlock($pe, $secDir + 8, $pe.Length - $secDir - 8, $null, 0)
    [void]$sha.TransformFinalBlock($e, 0, 0)
    $digest = [byte[]]$sha.Hash

    $sha256Alg = New-DerSeq @((New-DerOid '2.16.840.1.101.3.4.2.1'), (New-Der 0x05 $null))
    # SpcPeImageData { flags = {}, file = [0] { [2] { [0] "" } } }
    $peData = New-DerSeq @((New-Der 0x03 ([byte[]]@(0))), (New-Der 0xA0 (New-Der 0xA2 (New-Der 0x80 $null))))
    $spcBody = Join-Bytes @((New-DerSeq @((New-DerOid '1.3.6.1.4.1.311.2.1.15'), $peData)), (New-DerSeq @($sha256Alg, (New-Der 0x04 $digest))))
    $spc = New-Der 0x30 $spcBody
    $md = [System.Security.Cryptography.SHA256]::Create().ComputeHash($spcBody)

    $aType = New-DerSeq @((New-DerOid '1.2.840.113549.1.9.3'), (New-Der 0x31 (New-DerOid '1.3.6.1.4.1.311.2.1.4')))
    $aDig  = New-DerSeq @((New-DerOid '1.2.840.113549.1.9.4'), (New-Der 0x31 (New-Der 0x04 $md)))
    $attrs = Join-Bytes @($aType, $aDig)      # already in DER SET order (same length, content-type first)
    $hash = [System.Security.Cryptography.HashAlgorithmName]::SHA256
    $sig = $Key.Rsa.SignData([byte[]](New-Der 0x31 $attrs), $hash, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)

    $serial = [byte[]]$Key.SerialLe.Clone(); [Array]::Reverse($serial)
    $issuerSerial = New-DerSeq @($Key.IssuerDer, (New-DerUInt $serial))
    $signer = New-DerSeq @((New-DerUInt ([byte[]]@(1))), $issuerSerial, $sha256Alg, (New-Der 0xA0 $attrs),
        (New-DerSeq @((New-DerOid '1.2.840.113549.1.1.1'), (New-Der 0x05 $null))), (New-Der 0x04 $sig))
    $signed = New-DerSeq @((New-DerUInt ([byte[]]@(1))), (New-Der 0x31 $sha256Alg),
        (New-DerSeq @((New-DerOid '1.3.6.1.4.1.311.2.1.4'), (New-Der 0xA0 $spc))),
        (New-Der 0xA0 $Key.Der), (New-Der 0x31 $signer))
    $p7 = New-DerSeq @((New-DerOid '1.2.840.113549.1.7.2'), (New-Der 0xA0 $signed))

    $wlen = 8 + $p7.Length; $wpad = (8 - ($wlen % 8)) % 8
    $wc = Join-Bytes @([BitConverter]::GetBytes([uint32]($wlen + $wpad)), [BitConverter]::GetBytes([uint16]0x200), [BitConverter]::GetBytes([uint16]2), $p7, (New-Object byte[] $wpad))
    [BitConverter]::GetBytes([uint32]$pe.Length).CopyTo($pe, $secDir)
    [BitConverter]::GetBytes([uint32]$wc.Length).CopyTo($pe, $secDir + 4)
    $all = Join-Bytes @($pe, $wc)
    # PE checksum
    [Array]::Clear($all, $sumOff, 4)
    [uint64]$sum = 0
    $words = New-Object 'uint16[]' ([int][Math]::Ceiling($all.Length / 2)); [Buffer]::BlockCopy($all, 0, $words, 0, $all.Length)
    foreach ($w in $words) { $sum += $w }
    while ($sum -gt 0xFFFF) { $sum = ($sum -band 0xFFFF) + ($sum -shr 16) }
    [BitConverter]::GetBytes([uint32]($sum + $all.Length)).CopyTo($all, $sumOff)
    [System.IO.File]::WriteAllBytes($OutFile, $all)
}

# --- Linux password hash (sha512crypt), so your password is never stored in clear text ---
function Get-Sha512Crypt { param([string]$Password, [string]$Salt)
    $itoa = './0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    if (-not $Salt) {
        $r = New-Object byte[] 16; $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($r)
        $Salt = -join ($r | ForEach-Object { $itoa[$_ -band 63] })
    }
    $sha = [System.Security.Cryptography.SHA512]::Create()
    $p = [System.Text.Encoding]::UTF8.GetBytes($Password); $s = [System.Text.Encoding]::ASCII.GetBytes($Salt)
    $b = $sha.ComputeHash((Join-Bytes @($p, $s, $p)))
    $ms = New-Object System.IO.MemoryStream; $ms.Write($p, 0, $p.Length); $ms.Write($s, 0, $s.Length)
    for ($i = $p.Length; $i -gt 0; $i -= 64) { $ms.Write($b, 0, [Math]::Min(64, $i)) }
    for ($i = $p.Length; $i -gt 0; $i = $i -shr 1) { if ($i -band 1) { $ms.Write($b, 0, 64) } else { $ms.Write($p, 0, $p.Length) } }
    $a = $sha.ComputeHash($ms.ToArray())
    $ms = New-Object System.IO.MemoryStream; for ($i = 0; $i -lt $p.Length; $i++) { $ms.Write($p, 0, $p.Length) }
    $dp = $sha.ComputeHash($ms.ToArray()); $pp = New-Object byte[] $p.Length
    for ($i = 0; $i -lt $p.Length; $i++) { $pp[$i] = $dp[$i % 64] }
    $ms = New-Object System.IO.MemoryStream; for ($i = 0; $i -lt 16 + $a[0]; $i++) { $ms.Write($s, 0, $s.Length) }
    $ds = $sha.ComputeHash($ms.ToArray()); $ss = New-Object byte[] $s.Length
    for ($i = 0; $i -lt $s.Length; $i++) { $ss[$i] = $ds[$i % 64] }
    for ($r = 0; $r -lt 5000; $r++) {
        $ms = New-Object System.IO.MemoryStream
        if ($r -band 1) { $ms.Write($pp, 0, $pp.Length) } else { $ms.Write($a, 0, 64) }
        if ($r % 3) { $ms.Write($ss, 0, $ss.Length) }
        if ($r % 7) { $ms.Write($pp, 0, $pp.Length) }
        if ($r -band 1) { $ms.Write($a, 0, 64) } else { $ms.Write($pp, 0, $pp.Length) }
        $a = $sha.ComputeHash($ms.ToArray())
    }
    $sb = New-Object System.Text.StringBuilder; $x = 0; $y = 21; $z = 42
    for ($k = 0; $k -lt 21; $k++) {
        $v = ([int]$a[$x] -shl 16) -bor ([int]$a[$y] -shl 8) -bor [int]$a[$z]
        for ($n = 0; $n -lt 4; $n++) { [void]$sb.Append($itoa[$v -band 63]); $v = $v -shr 6 }
        $t = $x; $x = $y + 1; $y = $z + 1; $z = $t + 1
    }
    $v = [int]$a[63]; for ($n = 0; $n -lt 2; $n++) { [void]$sb.Append($itoa[$v -band 63]); $v = $v -shr 6 }
    return '$6$' + $Salt + '$' + $sb.ToString()
}
