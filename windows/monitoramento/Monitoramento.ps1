#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Instalar','Inicializacao','Sessao','Verificar')]
    [string]$Modo='Verificar',
    [switch]$Atualizado
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$configLocal = '__CONFIG_DPAPI__'
$versaoMonitoramento = '1.2.3'
$Pasta = $PSScriptRoot

function Get-Identidade { [Security.Principal.WindowsIdentity]::GetCurrent() }
function Get-Destino { Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PrimeYou-Monitoramento' }

function Get-PoliticaTarefas {
    # SYSTEM nao herda CurrentUser do instalador. Nao substituir politicas administrativas.
    foreach($escopo in 'MachinePolicy','UserPolicy','LocalMachine'){
        $politica=[string](Get-ExecutionPolicy -Scope $escopo)
        if($politica -in 'Restricted','AllSigned'){
            throw "Politica $escopo ($politica) incompativel com o PS1 atual. Consulte a administracao do Windows."
        }
    }
    if((Get-ExecutionPolicy -Scope MachinePolicy) -eq 'Undefined' -and (Get-ExecutionPolicy -Scope LocalMachine) -eq 'Undefined'){
        return ' -ExecutionPolicy RemoteSigned'
    }
    return ''
}

function New-Tarefas {
    param([string]$Destino)
    $agt = Join-Path $Destino 'Monitoramento.ps1'
    $conta=New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $opcoes=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
    $inicio=New-ScheduledTaskTrigger -AtStartup
    $login=New-ScheduledTaskTrigger -AtLogOn
    $login.Delay='PT30S'
    $login.Repetition=(New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)).Repetition
    $politica=Get-PoliticaTarefas
    foreach($tipo in 'Inicializacao','Sessao'){
        $argsAcao='-NoProfile -NonInteractive' + $politica + ' -File "' + $agt + '" -Modo ' + $tipo
        $acao=New-ScheduledTaskAction -Execute "$PSHOME\powershell.exe" -Argument $argsAcao -WorkingDirectory $Destino
        if($tipo -eq 'Inicializacao'){
            $gatilho=$inicio
            $descricao='PrimeYou: hardware, Windows e capacidade dos discos na inicializacao. Envio ao B2.'
        }else{
            $gatilho=$login
            $descricao='PrimeYou: usuario, CPU, RAM, disco do Windows, IPs e localizacao autorizada. Envio ao B2 a cada 5 minutos com usuario conectado.'
        }
        $task=New-ScheduledTask -Action $acao -Principal $conta -Trigger $gatilho -Settings $opcoes -Description $descricao
        [pscustomobject]@{Nome="PrimeYou-Monitoramento-$tipo";Tarefa=$task}
    }
}

function Proteger-Pasta([string]$dir){
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach($sid in 'S-1-5-18','S-1-5-32-544'){
        $id=[Security.Principal.SecurityIdentifier]::new($sid)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($id,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    if(!(Test-Path -LiteralPath $dir)){
        [void][IO.Directory]::CreateDirectory($dir,$acl)
    }else{
        $p=Get-Item -LiteralPath $dir -Force
        if(!$p.PSIsContainer -or ($p.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Destino invalido'}
        $atual=Get-Acl -LiteralPath $dir
        if(!$atual.AreAccessRulesProtected -or $atual.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544',(Get-Identidade).User.Value){throw 'Verifique o proprietario e as permissoes da pasta de instalacao.'}
        foreach($regra in $atual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){
            if($regra.IdentityReference.Value -notin 'S-1-5-18','S-1-5-32-544'){throw 'Pasta com acesso de terceiros.'}
        }
    }
}

function Salvar-Texto([string]$Caminho,[string]$Texto){
    $tmp=Join-Path (Split-Path -Parent $Caminho) ([IO.Path]::GetRandomFileName())
    try{
        [IO.File]::WriteAllText($tmp,$Texto,[Text.Encoding]::UTF8)
        if([IO.File]::Exists($Caminho)){
            [IO.File]::Replace($tmp,$Caminho,[System.Management.Automation.Language.NullString]::Value)
        }else{[IO.File]::Move($tmp,$Caminho)}
    }finally{if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp}}
}

function Testar-Tarefa([string]$Tipo,[string]$Destino){
    $nome="PrimeYou-Monitoramento-$Tipo"
    $relatorio=Join-Path $Destino "Relatorio-$Tipo.txt"
    $antes=(Get-ScheduledTaskInfo -TaskName $nome -TaskPath '\').LastRunTime
    $inicio=Get-Date
    Write-Host "[TESTE] Executando $nome. Aguarde o resultado do envio..."
    Start-ScheduledTask -TaskName $nome -TaskPath '\'
    do {
        Start-Sleep -Seconds 2
        $info=Get-ScheduledTaskInfo -TaskName $nome -TaskPath '\'
        $estado=(Get-ScheduledTask -TaskName $nome -TaskPath '\').State
        if($info.LastRunTime -gt $antes -and $estado -notin 'Running','Queued' -and $info.LastTaskResult -ne 267009){
            $novo=(Test-Path -LiteralPath $relatorio) -and (Get-Item -LiteralPath $relatorio).LastWriteTime -ge $inicio
            if(!$novo){
                throw "$nome nao gerou relatorio (codigo $($info.LastTaskResult)). Consulte o log Microsoft-Windows-PowerShell/Operational, evento 4100."
            }
            $linhas=Get-Content -LiteralPath $relatorio -Encoding UTF8
            $linhas | Where-Object {$_ -match '^\[(FALHA|AVISO|IGNORADO)\]'} | ForEach-Object {Write-Host $_}
            if($info.LastTaskResult -ne 0 -or $linhas -notcontains '[SUCESSO] Envio e verificacao no Backblaze B2'){
                throw "$nome com falha ou coleta parcial (codigo $($info.LastTaskResult)). Consulte $relatorio"
            }
            Write-Host "[SUCESSO] $Tipo executada pelo SYSTEM e confirmada no Backblaze B2."
            return
        }
    }while(((Get-Date)-$inicio).TotalSeconds -lt 250)
    throw "Tempo esgotado aguardando $nome. Confira o Agendador."
}

function Instalar-Agente {
    if(![Security.Principal.WindowsPrincipal]::new((Get-Identidade)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Execute o BAT como administrador.'}
    if(!$env:MON_B2_KEY_ID -or !$env:MON_B2_APPLICATION_KEY -or $env:MON_B2_BUCKET_ID -notmatch '^[a-zA-Z0-9]+$'){throw 'Credenciais incompletas no BAT.'}
    $destino=Get-Destino
    Proteger-Pasta $destino
    $arquivo=Join-Path $destino 'Monitoramento.ps1'
    $tarefas=@(New-Tarefas $destino)
    $controle=Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Localizacao - Time de TI.bat'
    $comandos=@"
@echo off
setlocal
title Time de TI - Localizacao
echo Esta escolha vale para sua conta neste computador, inclusive nos proximos logins.
echo Autorizar permite enviar as coordenadas ao Backblaze do Time de TI a cada
echo 5 minutos durante a sessao para gestao e seguranca corporativa.
echo Para revogar, abra este arquivo novamente e escolha R.
choice /C ARC /M "Autorizar (A), revogar (R) ou cancelar (C)"
if errorlevel 3 exit /b
if not errorlevel 1 exit /b
if errorlevel 2 (set "opcao=Nao") else (set "opcao=Sim")
reg add "HKCU\Software\TimeTI\Monitoramento" /v CoordenadasB2 /t REG_SZ /d "%opcao%" /f
if errorlevel 1 goto erro
echo Autorizacao de localizacao: %opcao%. Efeito na proxima coleta.
pause
exit /b 0
:erro
echo Falha ao salvar a escolha.
pause
exit /b 1
"@
    if((Test-Path -LiteralPath $controle) -and [IO.File]::ReadAllText($controle).Trim() -ne $comandos.Trim()){
        throw 'Ja existe outro arquivo Localizacao - Time de TI.bat na area de trabalho publica.'
    }
    if(!(Test-Path -LiteralPath $controle)){
        $stream=[IO.File]::Open($controle,'CreateNew','Write','None')
        try{
            $ascii=[Text.Encoding]::ASCII.GetBytes(($comandos -replace '\r?\n',"`r`n"))
            $stream.Write($ascii,0,$ascii.Length)
        }finally{$stream.Dispose()}
    }
    $conteudo=[IO.File]::ReadAllText($PSCommandPath)
    $marca='__CONFIG_'+'DPAPI__'
    if([regex]::Matches($conteudo,$marca).Count -ne 1){throw 'Modelo invalido.'}
    $config=@{Bucket=$env:MON_B2_BUCKET_ID;Key=$env:MON_B2_KEY_ID;Secret=$env:MON_B2_APPLICATION_KEY;Exe=$env:MON_EXECUTAVEL} | ConvertTo-Json -Compress
    Remove-Item -LiteralPath Env:MON_B2_APPLICATION_KEY -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.Security
    $protegido=[Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($config),$null,'LocalMachine')
    $blob=[BitConverter]::ToString($protegido).Replace('-','')
    $antigo=$null
    if([IO.File]::Exists($arquivo)){$antigo=[IO.File]::ReadAllText($arquivo)}
    $anteriores=@{}
    $alteradas=@()
    $registradas=@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop)
    foreach($t in $registradas){
        if($t.TaskName -in $tarefas.Nome){
            $anteriores[$t.TaskName]=Export-ScheduledTask -TaskName $t.TaskName -TaskPath '\'
        }elseif($t.TaskName -match '^PrimeYou-Monitoramento-S-1-[0-9-]+$' -and $t.Actions.Count -eq 1 -and $t.Actions[0].Arguments -like '*\Monitoramento\Monitoramento.ps1"*'){
            $anteriores[$t.TaskName]=Export-ScheduledTask -TaskName $t.TaskName -TaskPath '\'
        }
    }
    try{
        foreach($t in $registradas){
            if(!$anteriores.ContainsKey($t.TaskName)){continue}
            if($t.State -eq 'Running'){Stop-ScheduledTask -InputObject $t}
            Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath '\' -Confirm:$false
            $alteradas+=$t.TaskName
        }
        Salvar-Texto $arquivo ($conteudo.Replace($marca,$blob))
        foreach($t in $tarefas){
            Register-ScheduledTask -TaskName $t.Nome -InputObject $t.Tarefa -TaskPath '\' | Out-Null
            $alteradas+=$t.Nome
            $ver=Get-ScheduledTask -TaskName $t.Nome -TaskPath '\'
            if(!$ver.Settings.Enabled -or $ver.Principal.UserId -notin @('S-1-5-18',$t.Tarefa.Principal.UserId,([Security.Principal.SecurityIdentifier]::new('S-1-5-18')).Translate([Security.Principal.NTAccount]).Value) -or ($t.Nome -like '*Sessao' -and $ver.Triggers[0].Repetition.Interval -ne 'PT5M')){throw 'Falha na verificacao da tarefa.'}
            Write-Host "[SUCESSO] $($t.Nome) - SYSTEM"
        }
    }catch{
        $falha=$_
        if($antigo){Salvar-Texto $arquivo $antigo}
        foreach($nome in ($alteradas|Select-Object -Unique)){
            if($anteriores.ContainsKey($nome)){
                Register-ScheduledTask -TaskName $nome -Xml $anteriores[$nome] -TaskPath '\' -Force | Out-Null
            }else{
                Unregister-ScheduledTask -TaskName $nome -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue
            }
        }
        throw $falha
    }
    Write-Host "[SUCESSO] Arquivos instalados em $destino"
    Testar-Tarefa 'Inicializacao' $destino
    if((Get-CimInstance Win32_ComputerSystem).UserName){
        $teste=Join-Path $destino 'TesteInstalacao.txt'
        Salvar-Texto $teste ([string]$PID)
        try{Testar-Tarefa 'Sessao' $destino}
        finally{Remove-Item -LiteralPath $teste -ErrorAction SilentlyContinue}
    }else{
        Write-Host '[AVISO] Sem usuario no console. A tarefa de sessao sera executada no proximo login.'
    }
}


$chavePublicacao = 'sOjcZeTkJSIL+dOZYHNCYNXp6sh91prLPTt/M/w8Vege6E8fxCUntHUYTvWCTerHNjtuK3tPyqJqKU7i54ViAwrcgA7p6P1xi6oKpO02v9Tpap4HEJWR5qEXOsakRsSBkahgfgNCIbcKa8CpYwTX8VC/3/k7/ARv6jUqrcFJs2NRR6zXAM3ZQcnHJ0Kd/OoIMfZQgscoNP1APO7fv1GCAToi2l5NwRJyU85uerMd5rrodiqYJanKzMjsNo46Yyes+Wd/17D2A/Xh7x+zHr4HXUnfmHL44Vc6l4SgBu65mfRAB1m/kBUoyBMZQYZVbUHmFedAnvwfSrx39oN4W/UxQVORk5KSio+Op/LlD5sKvkgvMRjEIzoFmleLwOZsBudZmvgVL0n5s7AfflvZobmXjpIat8zR2BqVeUaOuIxD1SwS4dX/nFfVj3A4Alqku2ggr3++R3IEBDDLNTTr/cmVsawoDZYXjm9UUVIbwbdZ6Mm8HvuWW50Th/LwbaC/xRlN'
function Atualizar-Monitoramento {
    $base = 'https://raw.githubusercontent.com/PrimeYou012/primeyou-assets/main/windows'
    $ProgressPreference = 'SilentlyContinue'
    $tmp = Join-Path $Pasta ([IO.Path]::GetRandomFileName())
    $fase = 'consulta ao GitHub'
    try {
        $item = (Invoke-RestMethod -Uri "$base/versions.json" -TimeoutSec 10 -UseBasicParsing).monitoramentoSistema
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
        Invoke-WebRequest -Uri "$base/monitoramento/Monitoramento.ps1?v=$nova" -OutFile $tmp -UseBasicParsing -TimeoutSec 20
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
function Get-Coordenadas {
    $dados = [ordered]@{Estado='Nao consultada'; Latitude=$null; Longitude=$null; PrecisaoMetros=$null; Data=$null}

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
    $secret = $chaveB2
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
}


function Get-Fixos($so,$pc){
    $win=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $capacidades=@(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Where-Object Size | ForEach-Object {
        [ordered]@{Unidade=$_.DeviceID;TotalGiB=[math]::Round($_.Size/1GB,2)}
    })
    $exe=$null
    if($acesso.Exe -and $acesso.Exe -match '^[a-zA-Z]:\\.*\.exe$'){
        try{
            $a=Get-Item -LiteralPath $acesso.Exe
            $exe=@{Nome=$a.Name;UltimaModificacao=$a.LastWriteTime.ToString('o');Versao=$a.VersionInfo.FileVersion}
        }catch{Write-Output '[AVISO] Executavel indisponivel' | Add-Content -LiteralPath $log}
    }
    [ordered]@{
        Hostname=$pc.Name
        NumeroSerie=([string](Get-CimInstance Win32_BIOS).SerialNumber).Trim()
        Sistema=$so.Caption
        Versao=$win.DisplayVersion
        Build="$($so.Version).$($win.UBR)"
        InstalacaoSO=$so.InstallDate.ToString('o')
        UltimaInicializacao=$so.LastBootUpTime.ToString('o')
        Fabricante=$pc.Manufacturer
        Modelo=$pc.Model
        Processadores=@((Get-CimInstance Win32_Processor).Name)
        MemoriaTotalGiB=[math]::Round($pc.TotalPhysicalMemory/1GB,2)
        Executavel=$exe
        Discos=$capacidades
    }
}

function Get-DiscoSistema([string]$unidade){
    if($unidade -notmatch '^[A-Za-z]:$'){throw 'Unidade de sistema invalida'}
    $d=Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$unidade'"
    if(!$d.Size){throw 'Unidade do Windows indisponivel'}
    [ordered]@{
        Unidade=$d.DeviceID
        TotalGiB=[math]::Round($d.Size/1GB,2)
        LivreGiB=[math]::Round($d.FreeSpace/1GB,2)
        UsadoGiB=[math]::Round(($d.Size-$d.FreeSpace)/1GB,2)
        UsoPercentual=[math]::Round(100*(1-$d.FreeSpace/$d.Size),1)
    }
}

function Get-PermissaoPosicao {
    $teste=Join-Path $Pasta 'TesteInstalacao.txt'
    if((Test-Path -LiteralPath $teste) -and (Get-Item -LiteralPath $teste).LastWriteTime -gt (Get-Date).AddMinutes(-5)){
        return 'Teste de instalacao sem localizacao'
    }
    # A tarefa nao muda o registro nem inicia o servico. Respeita a opcao do dispositivo e da sessao.
    $caminho='Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'
    if(!('PrimeYou.Sessao' -as [type])){
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PrimeYou {
    public static class Sessao {
        [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
        [DllImport("wtsapi32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        public static extern bool WTSSendMessageW(IntPtr server, uint sessionId, string title, int titleLength,
            string message, int messageLength, int style, int timeout, out int response, bool wait);
    }
}
'@
    }
    $sessao=[PrimeYou.Sessao]::WTSGetActiveConsoleSessionId()
    if($sessao -eq [uint32]::MaxValue){return 'Sem console ativo'}
    $shell=Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sessao" | Sort-Object CreationDate | Select-Object -First 1
    if(!$shell){return 'Sessao ainda nao disponivel'}
    $sid=(Invoke-CimMethod -InputObject $shell -MethodName GetOwnerSid).Sid
    if($sid -notmatch '^S-1-[0-9-]+$'){return 'Usuario nao identificado'}
    $avisoLido=Join-Path $Pasta "AvisoTI-$sid.txt"
    if(!(Test-Path -LiteralPath $avisoLido)){
        $titulo='Time de TI'
        $aviso='O Time de TI coleta dados de hardware, usuário, rede e desempenho deste equipamento para gestão e segurança corporativa. Os relatórios são enviados ao Backblaze a cada 5 minutos durante a sessão. As coordenadas só são incluídas com autorização prévia. Para autorizar ou revogar, abra Localizacao - Time de TI.bat na área de trabalho. OK confirma apenas a leitura.'
        $resposta=0
        $ok=[PrimeYou.Sessao]::WTSSendMessageW([IntPtr]::Zero,$sessao,$titulo,2*$titulo.Length,$aviso,2*$aviso.Length,0x40,45,[ref]$resposta,$true)
        if(!$ok){return 'Aviso pendente'}
        Salvar-Texto $avisoLido 'Exibido'
    }
    if((Get-ItemPropertyValue -LiteralPath "HKLM:\$caminho" -Name Value -ErrorAction SilentlyContinue) -ne 'Allow'){return 'Localizacao desativada no dispositivo'}
    if((Get-Service lfsvc -ErrorAction SilentlyContinue).Status -ne 'Running'){return 'Servico de localizacao inativo'}
    foreach($chave in "Registry::HKEY_USERS\$sid\$caminho","Registry::HKEY_USERS\$sid\$caminho\NonPackaged"){
        if((Get-ItemPropertyValue -LiteralPath $chave -Name Value -ErrorAction SilentlyContinue) -ne 'Allow'){return 'Permissao de localizacao nao concedida pelo usuario'}
    }
    $opcao=Get-ItemPropertyValue -LiteralPath "Registry::HKEY_USERS\$sid\Software\TimeTI\Monitoramento" -Name CoordenadasB2 -ErrorAction SilentlyContinue
    if($opcao -ne 'Sim'){
        $identificador="$sid-$sessao-$($shell.CreationDate.Ticks)"
        $anterior=Get-Content -LiteralPath (Join-Path $Pasta 'PosicaoSessao.txt') -Raw -ErrorAction SilentlyContinue
        if($null -ne $opcao -or $anterior -ne "$identificador-Sim"){return 'Localizacao nao autorizada'}
    }
    return 'Autorizada'
}

function Get-PosicaoSessao {
    $geo=[ordered]@{Estado='Indisponivel';Latitude=$null;Longitude=$null;PrecisaoMetros=$null;Data=$null;Servico='Indisponivel'}
    try{
        $geo.Servico=[string](Get-Service lfsvc).Status
        $geo.Estado=Get-PermissaoPosicao
        if($geo.Estado -eq 'Autorizada'){
            $pos=Get-Coordenadas
            $pos['Servico']=$geo.Servico
            if($pos.Data -and [DateTimeOffset]::Parse($pos.Data) -lt [DateTimeOffset]::Now.AddMinutes(-5)){
                $geo.Estado='Sem posicao recente'
            }else{return $pos}
        }
    }catch{$geo.Estado='Localizacao indisponivel nesta sessao'}
    return $geo
}

function Get-Dinamicos($so,$pc){
    $cpu=$null
    try{
        $uso=(Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        if($null -ne $uso){$cpu=[math]::Round([double]$uso,1)}
    }catch{}
    if($null -eq $cpu){
        try{$cpu=(Get-CimInstance Win32_Processor|Measure-Object -Property LoadPercentage -Average).Average}catch{}
    }
    $discos=@()
    try{$discos=@(Get-DiscoSistema $so.SystemDrive)}catch{}
    $ips=@()
    try{$ips=@(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True'|ForEach-Object {$_.IPAddress}|Where-Object {$_})}catch{}
    $publico=$null
    try{$publico=([ipaddress](Invoke-RestMethod -Uri 'https://api.ipify.org?format=json' -TimeoutSec 8).ip).ToString()}catch{}
    $livre=$so.FreePhysicalMemory*1KB
    $total=$pc.TotalPhysicalMemory
    $geo=Get-PosicaoSessao
    [ordered]@{
        UsuarioConsole=$pc.UserName
        CpuUsoPercentual=$cpu
        MemoriaLivreGiB=[math]::Round($livre/1GB,2)
        MemoriaUsadaGiB=[math]::Round(($total-$livre)/1GB,2)
        MemoriaUsoPercentual=[math]::Round(100*(1-$livre/$total),1)
        Discos=$discos
        IpPublico=$publico
        IPsLocais=$ips
        Localizacao=$geo
        TempoLigadoSegundos=[math]::Floor(((Get-Date)-$so.LastBootUpTime).TotalSeconds)
    }
}

function Invoke-Coleta {
    $pc=Get-CimInstance Win32_ComputerSystem
    if($Modo -eq 'Sessao' -and [string]::IsNullOrWhiteSpace($pc.UserName)){
        return '[IGNORADO] Sem usuario conectado ao console. Nenhuma coleta ou envio.'
    }
    if(!$Atualizado -and $Modo -eq 'Sessao'){
        $resultado=Atualizar-Monitoramento
        Add-Content -LiteralPath $log -Value $resultado -Encoding UTF8
        if($resultado.StartsWith('[SUCESSO] Monitoramento atualizado')){
            & $PSCommandPath -Modo $Modo -Atualizado
            exit $LASTEXITCODE
        }
    }
    Add-Type -AssemblyName System.Security
    $bytes=[byte[]]::new($configLocal.Length/2)
    for($i=0;$i -lt $bytes.Length;$i++){$bytes[$i]=[Convert]::ToByte($configLocal.Substring($i*2,2),16)}
    $acesso=[Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect($bytes,$null,'LocalMachine'))|ConvertFrom-Json
    $BucketId=$acesso.Bucket
    $KeyId=$acesso.Key
    $chaveB2=ConvertTo-SecureString $acesso.Secret -AsPlainText -Force
    $acesso.Secret=$null
    $so=Get-CimInstance Win32_OperatingSystem
    $cache=Join-Path $Pasta 'DadosFixos.json'
    $fixos=$null
    if($Modo -eq 'Sessao' -and (Test-Path $cache)){
        try{$fixos=Get-Content $cache -Raw -Encoding UTF8|ConvertFrom-Json}catch{}
    }
    if(!$fixos -or $fixos.Hostname -ne $pc.Name -or [datetime]$fixos.UltimaInicializacao -ne $so.LastBootUpTime){
        $fixos=Get-Fixos $so $pc
        Salvar-Texto $cache ($fixos|ConvertTo-Json -Depth 6)
        '[SUCESSO] Dados fixos atualizados'
    }
    $dados=[ordered]@{TipoColeta=$Modo;VersaoMonitoramento=$versaoMonitoramento}
    if($fixos -is [Collections.IDictionary]){
        foreach($campo in $fixos.Keys){$dados[$campo]=$fixos[$campo]}
    }else{
        foreach($prop in $fixos.PSObject.Properties){$dados[$prop.Name]=$prop.Value}
    }
    if($Modo -eq 'Sessao'){
        $variaveis=Get-Dinamicos $so $pc
        if((Get-CimInstance Win32_ComputerSystem).UserName -ne $pc.UserName){
            return '[IGNORADO] Sessao alterada durante a coleta.'
        }
        foreach($campo in $variaveis.Keys){$dados[$campo]=$variaveis[$campo]}
        foreach($campo in 'CpuUsoPercentual','MemoriaUsoPercentual','Discos','UsuarioConsole','IpPublico','IPsLocais'){
            if($null -ne $dados[$campo] -and @($dados[$campo]).Count){"[SUCESSO] $campo"}
            else{"[FALHA] $campo";$script:parcial=$true}
        }
        if($null -ne $dados.Localizacao.Latitude){"[SUCESSO] Coordenadas"}
        else{"[AVISO] Coordenadas - $($dados.Localizacao.Estado)"}
    }
    $agora=Get-Date
    $dados.Coleta=$agora.ToString('o')
    $nome="$($pc.Name)-$($agora.ToUniversalTime().ToString('yyyyMMdd-HHmmssfff'))Z.json"
    $arquivo=Join-Path $Pasta $nome
    Salvar-Texto $arquivo ($dados|ConvertTo-Json -Depth 6)
    '[SUCESSO] JSON local'
    Send-Relatorio $arquivo $nome $dados.NumeroSerie
    '[SUCESSO] Envio e verificacao no Backblaze B2'
}

if($Modo -eq 'Verificar'){
    New-Tarefas (Get-Destino) | ForEach-Object {
        [pscustomobject]@{Tarefa=$_.Nome;Conta=$_.Tarefa.Principal.UserId;Gatilho=$_.Tarefa.Triggers[0].CimClass.CimClassName;Intervalo=$_.Tarefa.Triggers[0].Repetition.Interval}
    }
    return
}
if($Modo -eq 'Instalar'){Instalar-Agente;exit 0}
if(!(Get-Identidade).IsSystem -or $Pasta -ne (Get-Destino)){throw 'Execute a instalacao com Monitoramento.bat.'}
$log=Join-Path $Pasta "Relatorio-$Modo.txt"
$script:parcial=$false
"PrimeYou Monitoramento $versaoMonitoramento - $Modo - $(Get-Date -Format s)"|Set-Content -LiteralPath $log -Encoding UTF8
try{
    Invoke-Coleta | Add-Content -LiteralPath $log -Encoding UTF8
    if($script:parcial){exit 2}
    exit 0
}catch{
    $msg=if($_.Exception.Message -match '^(Falha na etapa de|Numero de serie)'){$_.Exception.Message}else{"$($_.Exception.GetType().Name) na linha $($_.InvocationInfo.ScriptLineNumber)"}
    "[FALHA] $msg"|Add-Content -LiteralPath $log -Encoding UTF8
    exit 1
}
