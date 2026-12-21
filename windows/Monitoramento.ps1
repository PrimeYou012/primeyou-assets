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
$configLocal = '__CONFIG_DPAPI__'
$versaoMonitoramento = '1.1.2'
$chavePublicacao = 'sOjcZeTkJSIL+dOZYHNCYNXp6sh91prLPTt/M/w8Vege6E8fxCUntHUYTvWCTerHNjtuK3tPyqJqKU7i54ViAwrcgA7p6P1xi6oKpO02v9Tpap4HEJWR5qEXOsakRsSBkahgfgNCIbcKa8CpYwTX8VC/3/k7/ARv6jUqrcFJs2NRR6zXAM3ZQcnHJ0Kd/OoIMfZQgscoNP1APO7fv1GCAToi2l5NwRJyU85uerMd5rrodiqYJanKzMjsNo46Yyes+Wd/17D2A/Xh7x+zHr4HXUnfmHL44Vc6l4SgBu65mfRAB1m/kBUoyBMZQYZVbUHmFedAnvwfSrx39oN4W/UxQVORk5KSio+Op/LlD5sKvkgvMRjEIzoFmleLwOZsBudZmvgVL0n5s7AfflvZobmXjpIat8zR2BqVeUaOuIxD1SwS4dX/nFfVj3A4Alqku2ggr3++R3IEBDDLNTTr/cmVsawoDZYXjm9UUVIbwbdZ6Mm8HvuWW50Th/LwbaC/xRlN'
function Atualizar-Monitoramento {
    $base = 'https://raw.githubusercontent.com/PrimeYou012/primeyou-assets/main/windows'
    $ProgressPreference = 'SilentlyContinue'
    $tmp = Join-Path $Pasta ([IO.Path]::GetRandomFileName())
    $fase = 'consulta ao GitHub'
    try {
        $item = (Invoke-RestMethod -Uri "$base/versions.json" -TimeoutSec 10 -UseBasicParsing).monitoramento
        $nova = [string]$item.version
        if ($nova -notmatch '^\d+\.\d+\.\d+$') { throw 'Versao invalida' }
        if ([version]$nova -le [version]$versaoMonitoramento) {
            return "[SUCESSO] Monitoramento $versaoMonitoramento - nenhuma versao mais recente"
        }
        $fase = 'assinatura da versao'
        $hash = [string]$item.files[0].sha256
        if ($hash -cnotmatch '^[a-f0-9]{64}$') { throw 'SHA256 invalido' }
        $rsa = [Security.Cryptography.RSA]::Create()
        try {
            $pub = [Security.Cryptography.RSAParameters]::new()
            $pub.Modulus = [Convert]::FromBase64String($chavePublicacao)
            $pub.Exponent = [byte[]](1,0,1)
            $rsa.ImportParameters($pub)
            $msg = [Text.Encoding]::UTF8.GetBytes("Monitoramento.ps1|$nova|$hash")
            if (!$rsa.VerifyData($msg,[Convert]::FromBase64String($item.signature),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)) { throw 'Assinatura invalida' }
        } finally { $rsa.Dispose() }
        $fase = 'download e SHA256'
        Invoke-WebRequest -Uri "$base/Monitoramento.ps1?v=$nova" -OutFile $tmp -UseBasicParsing -TimeoutSec 20
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -ne $hash) { throw 'Hash invalido' }
        $fase = 'validacao do PS1'
        $texto = [IO.File]::ReadAllText($tmp)
        $marca = '__CONFIG_' + 'DPAPI__'
        if ([regex]::Matches($texto,$marca).Count -ne 1 -or !$texto.Contains("`$versaoMonitoramento = '$nova'") -or $configLocal -notmatch '^[a-f0-9]+$') { throw 'Modelo invalido' }
        $texto = $texto.Replace($marca,$configLocal)
        $erros = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($texto,[ref]$null,[ref]$erros)
        if ($erros.Count) { throw 'Sintaxe invalida' }
        $fase = 'substituicao local'
        [IO.File]::WriteAllText($tmp,$texto,[Text.Encoding]::UTF8)
        [IO.File]::Replace($tmp,$PSCommandPath,[System.Management.Automation.Language.NullString]::Value)
        return "[SUCESSO] Monitoramento atualizado de $versaoMonitoramento para $nova"
    } catch {
        return "[AVISO] Falha na etapa de $fase. Mantida a versao $versaoMonitoramento"
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    }
}
if ($Agendado) {
    $log = Join-Path $Pasta 'Relatorio.txt'
    "MONITORAMENTO - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Set-Content -LiteralPath $log -Encoding UTF8
    try {
        Atualizar-Monitoramento | Add-Content -LiteralPath $log -Encoding UTF8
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
$chaveB2 = $null
if ($configLocal -notlike '__*') {
    # Apenas a copia instalada recebe o bloco protegido pelo Windows.
    $segredo = ConvertTo-SecureString -String $configLocal
    $acesso = ([pscredential]::new('local',$segredo)).GetNetworkCredential().Password | ConvertFrom-Json
    if (!$BucketId) { $BucketId = $acesso.Bucket }
    if (!$KeyId) { $KeyId = $acesso.Key }
    if (!$Executavel) { $Executavel = $acesso.Exe }
    $chaveB2 = ConvertTo-SecureString -String $acesso.Secret -AsPlainText -Force
    $acesso = $null
    $segredo = $null
}
function Install-StatusMonitoramento([string]$Diretorio) {
    # Aplicativo de bandeja do Windows. O script executa no mesmo processo do indicador.
    $codigo = @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Management.Automation;
using System.Threading.Tasks;
using System.Windows.Forms;
[assembly: System.Reflection.AssemblyTitle("PrimeYou - Monitoramento")]
[assembly: System.Reflection.AssemblyDescription("Monitoramento de maquinas PrimeYou")]
public static class PrimeYouMonitoramento {
    [STAThread]
    public static int Main(string[] args) {
        string pasta = AppDomain.CurrentDomain.BaseDirectory;
        string arquivo = Path.Combine(pasta, "Monitoramento.ps1");
        string log = Path.Combine(pasta, "Relatorio.txt");
        if (args.Length != 1 || !String.Equals(args[0], arquivo, StringComparison.OrdinalIgnoreCase)) return 1;
        using (var status = new NotifyIcon())
        using (var menu = new ContextMenuStrip())
        using (var relogio = new Timer()) {
            status.Icon = SystemIcons.Information;
            status.Text = "PrimeYou - Monitoramento de maquina e localizacao permitida";
            menu.Items.Add("PrimeYou - Monitoramento em andamento").Enabled = false;
            menu.Items.Add("Abrir relatorio", null, delegate {
                if (File.Exists(log)) Process.Start(Path.Combine(Environment.SystemDirectory, "notepad.exe"), "\"" + log + "\"");
            });
            status.ContextMenuStrip = menu;
            status.Visible = true;
            var rotina = Task.Run(() => {
                try {
                    using (var ps = PowerShell.Create()) {
                        ps.AddCommand(arquivo).AddParameter("Agendado").Invoke();
                        object resultado = ps.Runspace.SessionStateProxy.GetVariable("LASTEXITCODE");
                        return resultado == null ? (ps.HadErrors ? 1 : 0) : Convert.ToInt32(resultado);
                    }
                } catch (Exception e) {
                    File.AppendAllText(log, Environment.NewLine + "[FALHA] Monitoramento: " + e.GetType().Name + Environment.NewLine);
                    return 1;
                }
            });
            relogio.Interval = 250;
            relogio.Tick += delegate { if (rotina.IsCompleted) Application.ExitThread(); };
            relogio.Start();
            Application.Run();
            status.Visible = false;
            return rotina.IsFaulted ? 1 : rotina.Result;
        }
    }
}
'@
    $destino = Join-Path $Diretorio 'PrimeYou.Monitoramento.exe'
    $temp = Join-Path $Diretorio ("PrimeYou." + [guid]::NewGuid().ToString('N') + '.exe')
    try {
        Add-Type -TypeDefinition $codigo -ReferencedAssemblies 'System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll',([System.Management.Automation.PowerShell].Assembly.Location) -OutputAssembly $temp -OutputType WindowsApplication -ErrorAction Stop
        if (Test-Path -LiteralPath $destino) {
            [IO.File]::Replace($temp,$destino,[System.Management.Automation.Language.NullString]::Value)
        } else { [IO.File]::Move($temp,$destino) }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
    return $destino
}
if ($Instalar) {
    if (!$chaveB2 -or !$BucketId -or !$KeyId) { throw 'Complete as credenciais no BAT.' }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $tarefa = 'PrimeYou-Monitoramento-' + $id.User.Value
    $programa = Join-Path $Pasta 'Monitoramento.ps1'
    if ((Get-Item -LiteralPath $PSCommandPath).FullName -ne (Get-Item -LiteralPath $programa).FullName) { throw 'Execute o instalador BAT.' }
    $indicador = Install-StatusMonitoramento $Pasta
    $acao = New-ScheduledTaskAction -Execute $indicador -Argument ('"' + $programa + '"')
    $gatilho = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
    $conta = New-ScheduledTaskPrincipal -UserId $id.User.Value -LogonType Interactive -RunLevel Limited
    $opcoes = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
    Register-ScheduledTask -TaskName $tarefa -Description 'Coleta dados do computador e localizacao permitida e envia o JSON ao Backblaze B2 a cada 5 minutos.' -Action $acao -Trigger $gatilho -Principal $conta -Settings $opcoes -Force | Out-Null
    $registro = Get-ScheduledTask -TaskName $tarefa
    if ($registro.Triggers[0].Repetition.Interval -ne 'PT5M' -or !$registro.Settings.Enabled) { throw 'Verifique a tarefa no Agendador.' }
    Write-Output '[SUCESSO] Tarefa registrada a cada 5 minutos'
    exit 0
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
function Start-ServicoLocalizacao {
    $etapa = 'consulta'
    try {
        $svc = Get-Service -Name lfsvc -ErrorAction Stop
        if ($svc.Status -eq 'Running') { return 'Em execucao' }
        $limite = [TimeSpan]::FromSeconds(12)
        if ($svc.Status -eq 'StopPending') { $svc.WaitForStatus('Stopped',$limite) }
        if ($svc.Status -eq 'PausePending') { $svc.WaitForStatus('Paused',$limite) }
        if ($svc.Status -eq 'Paused') {
            $etapa = 'retomada'
            Resume-Service -Name lfsvc -ErrorAction Stop
        } elseif ($svc.Status -eq 'Stopped') {
            if ($svc.StartType -eq 'Disabled') {
                $policy = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors' -ErrorAction SilentlyContinue
                if ($policy.DisableLocation -eq 1 -or $policy.DisableWindowsLocationProvider -eq 1 -or $policy.DisableSensors -eq 1) {
                    return 'Desativado por politica'
                }
                $etapa = 'alterar de Desativado para Manual (requer administrador)'
                Set-Service -Name lfsvc -StartupType Manual -ErrorAction Stop
            }
            $etapa = 'inicializacao'
            Start-Service -Name lfsvc -ErrorAction Stop
        }
        $etapa = 'espera pelo servico'
        $svc.WaitForStatus('Running',$limite)
        return 'Iniciado'
    } catch {
        return "Falha na etapa de $etapa"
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
$estadoServico = 'Nao consultado'
if ($Localizacao -or $AbrirConfiguracoes) {
    $estadoServico = Start-ServicoLocalizacao
    Registrar-Rotina "Servico de localizacao (lfsvc) - $estadoServico" ($estadoServico -in 'Em execucao','Iniciado')
    if (!$Automatico) { Write-Host "Servico de localizacao (lfsvc): $estadoServico" }
}
$geo = Get-Coordenadas
$geo['Servico'] = $estadoServico
$motivo = $geo.Estado
if ($motivo -match 'Denied') { $motivo = 'Acesso negado pelo Windows' }
Registrar-Rotina "Coordenadas - $motivo" ($null -ne $geo.Latitude -and $null -ne $geo.Longitude)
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
    VersaoMonitoramento=$versaoMonitoramento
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
