#requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Instalar,
    [switch]$Agendado,
    [switch]$Manual,
    [switch]$Automatico,
    [string]$Executavel,
    [switch]$Localizacao,
    [switch]$AbrirConfiguracoes,
    [switch]$SemIpPublico,
    [switch]$Enviar,
    [ValidatePattern('^[a-zA-Z0-9]+$')][string]$BucketId,
    [string]$KeyId,
    [string]$Pasta = "$env:LOCALAPPDATA\Monitoramento"
)
$ErrorActionPreference = 'Stop'
$config = Join-Path $Pasta 'Acesso.xml'
if ($Agendado) {
    $log = Join-Path $Pasta 'Relatorio.txt'
    "MONITORAMENTO - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Set-Content -LiteralPath $log -Encoding UTF8
    try {
        & $PSCommandPath -Automatico -Pasta $Pasta | Add-Content -LiteralPath $log -Encoding UTF8
        exit $LASTEXITCODE
    } catch {
        '[FALHA] Execucao interrompida' | Add-Content -LiteralPath $log -Encoding UTF8
        exit 1
    }
}
function Registrar-Rotina($nomeRotina, [bool]$ok) {
    if (!$Automatico) { return }
    if ($ok) { Write-Output "[SUCESSO] $nomeRotina" }
    else { $script:falhou = $true; Write-Output "[FALHA] $nomeRotina" }
}
if ($Automatico) {
    $Manual = $false
    $AbrirConfiguracoes = $false
    $Localizacao = $true
    $Enviar = $true
    $WarningPreference = 'SilentlyContinue'
    $ProgressPreference = 'SilentlyContinue'
    $script:falhou = $false
    if (!$Executavel) { $Executavel = $env:MON_EXECUTAVEL }
}
$rotina = 'Configuracao'
try {
if (!$PSBoundParameters.ContainsKey('BucketId') -and $env:MON_B2_BUCKET_ID) { $BucketId = $env:MON_B2_BUCKET_ID }
if (!$PSBoundParameters.ContainsKey('KeyId') -and $env:MON_B2_KEY_ID) { $KeyId = $env:MON_B2_KEY_ID }
$chaveB2 = $null
if ($env:MON_B2_APPLICATION_KEY) {
    $chaveB2 = [Security.SecureString]::new()
    foreach ($caractere in $env:MON_B2_APPLICATION_KEY.ToCharArray()) { $chaveB2.AppendChar($caractere) }
    $chaveB2.MakeReadOnly()
    $env:MON_B2_APPLICATION_KEY = $null
}
if ($Instalar) {
    if (!$chaveB2 -or !$BucketId -or !$KeyId) { throw 'Complete as credenciais no BAT.' }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $tarefa = 'PrimeYou-Monitoramento-' + $id.User.Value
    $programa = Join-Path $Pasta 'Monitoramento.ps1'
    if ((Get-Item -LiteralPath $PSCommandPath).FullName -ne (Get-Item -LiteralPath $programa).FullName) { throw 'Execute o instalador BAT.' }
    $acao = New-ScheduledTaskAction -Execute "$PSHOME\powershell.exe" -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -File "' + $programa + '" -Agendado')
    $gatilho = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
    $conta = New-ScheduledTaskPrincipal -UserId $id.User.Value -LogonType Interactive -RunLevel Limited
    $opcoes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
    # Export-Clixml protege SecureString com DPAPI do usuario atual no Windows.
    [pscustomobject]@{Bucket=$BucketId;Key=$KeyId;Secret=$chaveB2;Exe=$env:MON_EXECUTAVEL} |
        Export-Clixml -LiteralPath $config -Force
    Register-ScheduledTask -TaskName $tarefa -Description 'Coleta dados do computador e localizacao permitida e envia o JSON ao Backblaze B2 a cada 5 minutos.' -Action $acao -Trigger $gatilho -Principal $conta -Settings $opcoes -Force | Out-Null
    $registro = Get-ScheduledTask -TaskName $tarefa
    if ($registro.Triggers[0].Repetition.Interval -ne 'PT5M' -or !$registro.Settings.Enabled) { throw 'Verifique a tarefa no Agendador.' }
    Write-Output '[SUCESSO] Tarefa registrada a cada 5 minutos'
    exit 0
}
if (!$chaveB2 -and (Test-Path -LiteralPath $config)) {
    $acesso = Import-Clixml -LiteralPath $config
    $chaveB2 = $acesso.Secret
    if (!$BucketId) { $BucketId = $acesso.Bucket }
    if (!$KeyId) { $KeyId = $acesso.Key }
    if (!$Executavel) { $Executavel = $acesso.Exe }
}
if ($Manual) {
    $Localizacao = $true
    $AbrirConfiguracoes = $false
    Write-Host 'Monitoramento | Windows 11 Pro | Execucao unica'
    Write-Host 'O JSON inclui usuario, serie, IPs e coordenadas disponiveis. IP publico via ipify.'
    if (!$Executavel) {
        $Executavel = (Read-Host 'Caminho do .exe para verificar (Enter para ignorar)').Trim().Trim('"')
    }
}
if ($Enviar -and !$BucketId) { throw 'Informe -BucketId para enviar.' }
if ($Executavel) {
    try {
    $arquivo = Get-Item -LiteralPath $Executavel
    if ($arquivo.Extension -ne '.exe' -or $arquivo.PSIsContainer) { throw 'Indique um arquivo .exe' }
    Registrar-Rotina 'Versao e data do executavel' $true
    } catch {
        if (!$Automatico) { throw }
        $Executavel = $null
        Registrar-Rotina 'Executavel invalido ou inacessivel' $false
    }
} elseif ($Automatico) { Write-Output '[IGNORADO] Executavel nao configurado' }
function Enable-LocalizacaoManual {
    $base = 'Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'
    $politica = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' -ErrorAction SilentlyContinue
    if ($politica.DisableLocation -eq 1 -or $politica.DisableWindowsLocationProvider -eq 1 -or $politica.DisableSensors -eq 1) {
        Write-Warning 'Localizacao restrita por politica. Nenhuma configuracao alterada.'
        return
    }
    $opcoes = @(
        @{Caminho="HKLM:\$base"; Nome='servico de localizacao para este computador (requer administrador)'}
        @{Caminho="HKCU:\$base"; Nome='acesso a localizacao para aplicativos do usuario atual'}
        @{Caminho="HKCU:\$base\NonPackaged"; Nome='acesso a localizacao para TODOS os aplicativos desktop do usuario atual'}
    )
    foreach ($item in $opcoes) {
        $chave = $item.Caminho
        $valor = Get-ItemPropertyValue -LiteralPath $chave -Name Value -ErrorAction SilentlyContinue
        if ($valor -eq 'Allow') { continue }
        if ($valor -ne 'Deny') {
            Write-Warning "Estado indefinido para $($item.Nome). Mantido sem alteracao."
            continue
        }
        if ((Read-Host "Ativar $($item.Nome)? A mudanca permanece apos o teste. [S/N]") -ne 'S') { return }
        try {
            Set-ItemProperty -LiteralPath $chave -Name Value -Value 'Allow'
            if ((Get-ItemPropertyValue -LiteralPath $chave -Name Value) -ne 'Allow') { throw 'Valor nao confirmado' }
            Write-Host "Ativado: $($item.Nome)"
        } catch {
            Write-Warning "Falha ao ativar $($item.Nome). Verifique privilegios e politicas."
            return
        }
    }
}
function Get-Coordenadas {
    $dados = [ordered]@{Estado='Nao consultada'; Latitude=$null; Longitude=$null; PrecisaoMetros=$null; Data=$null}
    if (!$Localizacao -and !$AbrirConfiguracoes) { return $dados }
    $sensor = $null
    try {
        Add-Type -AssemblyName System.Device
        $sensor = New-Object System.Device.Location.GeoCoordinateWatcher
        $null = $sensor.TryStart($true,[timespan]::FromSeconds(12))
        $espera = [Diagnostics.Stopwatch]::StartNew()
        while ($sensor.Status -in 'NoData','Initializing' -and $sensor.Permission -ne 'Denied' -and $espera.Elapsed.TotalSeconds -lt 15) {
            Start-Sleep -Milliseconds 500
        }
        $pos = $sensor.Position
        $dados.Estado = "$($sensor.Status) / $($sensor.Permission)"
        if ($sensor.Permission -eq 'Granted' -and !$pos.Location.IsUnknown) {
            $dados.Latitude = $pos.Location.Latitude
            $dados.Longitude = $pos.Location.Longitude
            $dados.Data = $pos.Timestamp.ToString('o')
            if (![double]::IsNaN($pos.Location.HorizontalAccuracy)) {
                $dados.PrecisaoMetros = $pos.Location.HorizontalAccuracy
            }
        }
    } catch { $dados.Estado='Sensor indisponivel. Use Windows PowerShell 5.1.' }
    finally { if ($sensor) { $sensor.Dispose() } }
    if ($AbrirConfiguracoes -and $null -eq $dados.Latitude) {
        Start-Process 'ms-settings:privacy-location'
        Write-Warning 'Confira as permissoes de localizacao e execute novamente.'
    }
    return $dados
}
function Send-Relatorio([string]$Caminho,[string]$Nome,[string]$Serie) {
    $Serie = $Serie.Trim()
    if ($Serie -match '^(?:[.\s-]*|0+|unknown|none|default string|system serial number|to be filled by o.e.m.?)$') {
        throw 'Numero de serie ausente ou invalido. Arquivo local preservado. Envio cancelado.'
    }
    $pastaSerie = $Serie -replace '[/\\\x00-\x1f\x7f]', '_'
    $prefixo = 'monitoramentoMaquinas/'
    $objeto = "$prefixo$pastaSerie/$Nome"
    $codificado = "$prefixo$([uri]::EscapeDataString($pastaSerie))/$([uri]::EscapeDataString($Nome))"
    $destino = $BucketId
    $secret = $chaveB2
    if ($Automatico -and !$secret) { throw 'Application Key ausente no BAT' }
    if (!$secret) {
        Write-Host 'Chave ausente. Preencha MON_B2_APPLICATION_KEY no Monitoramento.bat ou cole a chave abaixo.'
        $secret = Read-Host "Application Key para $destino (entrada oculta, Enter vazio cancela)" -AsSecureString
    }
    if (!$secret.Length) {
        Write-Warning 'Envio cancelado sem chave. O JSON permanece salvo no computador.'
        return
    }
    $cred = [pscredential]::new($KeyId,$secret)
    $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(
        "$($cred.UserName):$($cred.GetNetworkCredential().Password)"))
    $etapa = 'autorizacao'
    try {
        $auth = Invoke-RestMethod -Uri 'https://api.backblazeb2.com/b2api/v4/b2_authorize_account' -Headers @{Authorization="Basic $basic"} -TimeoutSec 30
        $permitido = [string]$auth.apiInfo.storageApi.allowed.namePrefix
        if (!$objeto.StartsWith($permitido,[StringComparison]::Ordinal)) {
            Write-Warning "A chave exige o prefixo '$permitido'. Pasta configurada: '$prefixo'."
            $etapa = 'validacao do prefixo'
            throw 'Prefixo incompatível'
        }
        $etapa = 'acesso ao bucket'
        $url = "$($auth.apiInfo.storageApi.apiUrl)/b2api/v4/b2_get_upload_url?bucketId=$BucketId"
        $dest = Invoke-RestMethod -Uri $url -Headers @{Authorization=$auth.authorizationToken} -TimeoutSec 30
        $etapa = 'envio'
        $hash = (Get-FileHash -LiteralPath $Caminho -Algorithm SHA1).Hash.ToLowerInvariant()
        $headers = @{Authorization=$dest.authorizationToken; 'X-Bz-File-Name'=$codificado; 'X-Bz-Content-Sha1'=$hash}
        $res = Invoke-RestMethod -Method Post -Uri $dest.uploadUrl -Headers $headers -InFile $Caminho -ContentType 'application/json' -TimeoutSec 60
        if ($res.contentSha1 -ne $hash -or $res.fileName -cne $objeto) { throw 'Resposta inesperada' }
    } catch {
        $status = $_.Exception.Response.StatusCode
        if ($status) { $status = " HTTP $([int]$status) ($status)." }
        throw "Falha na etapa de $etapa do B2. Copia local preservada.$status"
    }
    if (!$Automatico) { Write-Host "Enviado e verificado em $destino/$objeto" }
}
$rotina = 'Coleta do sistema e hardware'
$so = Get-CimInstance Win32_OperatingSystem
$pc = Get-CimInstance Win32_ComputerSystem
$win = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
if ($Manual) { Enable-LocalizacaoManual }
$geo = Get-Coordenadas
Registrar-Rotina 'Coordenadas' ($null -ne $geo.Latitude -and $null -ne $geo.Longitude)
if ($Manual) {
    Write-Host "Localizacao: $($geo.Estado)"
    if ($null -eq $geo.Latitude) { Write-Warning 'Sem coordenadas nesta coleta. Tente novamente em alguns instantes.' }
}
$publico = $null
if (!$SemIpPublico) {
    try { $publico = ([ipaddress](Invoke-RestMethod -Uri 'https://api.ipify.org?format=json' -TimeoutSec 8).ip).ToString() }
    catch { Write-Warning 'IP publico indisponivel.' }
    Registrar-Rotina 'IP publico' ([bool]$publico)
}
$agora = Get-Date
$dados = [ordered]@{
    Coleta=$agora.ToString('o')
    Hostname=$pc.Name
    Sistema=$so.Caption
    Versao=$win.DisplayVersion
    Build="$($so.Version).$($win.UBR)"
    InstalacaoSO=$so.InstallDate.ToString('o')
    UltimaInicializacao=$so.LastBootUpTime.ToString('o')
    TempoLigadoSegundos=[math]::Floor(($agora-$so.LastBootUpTime).TotalSeconds)
    Fabricante=$pc.Manufacturer
    Modelo=$pc.Model
    Processadores=@((Get-CimInstance Win32_Processor).Name)
    MemoriaTotalGiB=[math]::Round($pc.TotalPhysicalMemory/1GB,2)
    MemoriaLivreGiB=[math]::Round($so.FreePhysicalMemory/1MB,2)
    UsuarioConsole=$pc.UserName
    Localizacao=$geo
    IpPublico=$publico
    IPsLocais=@(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' | ForEach-Object { $_.IPAddress } | Where-Object { $_ })
    NumeroSerie=(Get-CimInstance Win32_BIOS).SerialNumber
    Executavel=$(if ($Executavel) { @{Nome=$arquivo.Name; UltimaModificacao=$arquivo.LastWriteTime.ToString('o'); Versao=$arquivo.VersionInfo.FileVersion} })
    Discos=@(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Where-Object Size | ForEach-Object {
        [ordered]@{
            Unidade=$_.DeviceID
            TotalGiB=[math]::Round($_.Size/1GB,2)
            LivreGiB=[math]::Round($_.FreeSpace/1GB,2)
            UsadoGiB=[math]::Round(($_.Size-$_.FreeSpace)/1GB,2)
            UsoPercentual=[math]::Round(100*(1-$_.FreeSpace/$_.Size),1)
        }
    })
}
Registrar-Rotina 'Sistema e hardware' ([bool]($dados.Hostname -and $dados.Sistema -and $dados.Processadores -and $dados.MemoriaTotalGiB))
Registrar-Rotina 'Usuario do console' ([bool]$dados.UsuarioConsole)
Registrar-Rotina 'IP local' ($dados.IPsLocais.Count -gt 0)
Registrar-Rotina 'Numero de serie' (![string]::IsNullOrWhiteSpace($dados.NumeroSerie))
Registrar-Rotina 'Uso dos discos' ($dados.Discos.Count -gt 0)
$rotina = 'Gravacao do JSON local'
$nome = "$($pc.Name)-$($agora.ToUniversalTime().ToString('yyyyMMdd-HHmmssfff'))Z.json"
$dir = [IO.Directory]::CreateDirectory($Pasta)
$caminho = Join-Path $dir.FullName $nome
[IO.File]::WriteAllText($caminho, ($dados | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
if ($Automatico) { Registrar-Rotina $rotina $true } else { Write-Host "Arquivo local: $caminho" }
if ($Manual) {
    $Enviar = (Read-Host 'Enviar este JSON ao Backblaze B2 agora? [S/N]') -eq 'S'
}
if ($Enviar) {
    $rotina = 'Envio e verificacao no Backblaze B2'
    Send-Relatorio $caminho $nome $dados.NumeroSerie
    Registrar-Rotina $rotina $true
}
} catch {
    if (!$Automatico) { throw }
    if ($_.Exception.Message -match '^(Falha na etapa de |Application Key ausente|Numero de serie ausente)') {
        $rotina += ' - ' + $_.Exception.Message
    }
    Registrar-Rotina $rotina $false
    if ($rotina -notlike 'Envio*') { Write-Output '[IGNORADO] Envio ao Backblaze B2' }
}
if ($Automatico) {
    if ($script:falhou) { Write-Output 'Resultado: COM FALHAS'; exit 2 }
    Write-Output 'Resultado: SUCESSO'
    exit 0
}
