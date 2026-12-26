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
$versaoMonitoramento = '1.6.2'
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
            $descricao='PrimeYou: usuario, CPU, RAM, disco do Windows e IPs. Envio ao B2 a cada 5 minutos com usuario conectado.'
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
        $secao=[Security.AccessControl.AccessControlSections]::Access
        $esperada=$acl.GetSecurityDescriptorSddlForm($secao)
        # O Windows pode acrescentar a marca AI sem mudar as regras de acesso.
        $regras=$esperada.Substring($esperada.IndexOf('('))
        if(!($atual.GetSecurityDescriptorSddlForm($secao).EndsWith($regras)) -or $atual.Access.Count -ne 2){
            # Nao propagar permissoes por links ou juncoes.
            $pastas=New-Object 'System.Collections.Generic.Stack[string]'
            $pastas.Push($dir)
            while($pastas.Count){
                foreach($filho in (Get-ChildItem -LiteralPath ($pastas.Pop()) -Force -ErrorAction Stop)){
                    if($filho.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Instalacao bloqueada. Link ou juncao na pasta de destino.'}
                    if($filho.PSIsContainer){$pastas.Push($filho.FullName)}
                }
            }
            $atual.SetSecurityDescriptorSddlForm($esperada,$secao)
            [IO.Directory]::SetAccessControl($dir,$atual)
            $confirmada=Get-Acl -LiteralPath $dir -ErrorAction Stop
            if(!$confirmada.AreAccessRulesProtected -or ($confirmada.Access.Count -ne 2) -or !($confirmada.GetSecurityDescriptorSddlForm($secao).EndsWith($regras))){
                throw 'Falha ao validar permissoes da pasta de instalacao.'
            }
            Write-Host '[SUCESSO] Permissoes da pasta corrigidas para SYSTEM e Administradores.'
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
        Testar-Tarefa 'Sessao' $destino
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
function Testar-Serie([string]$valor){
    return $valor.Trim() -notmatch '^(?:[.\s-]*|0+|unknown|none|default string|system serial number|to be filled by o\.e\.m\.?|n/?a|not specified)$'
}

function Get-IdentificadorMaquina([string]$serie){
    if(Testar-Serie $serie){return $serie.Trim()}
    $idLocal=Join-Path $Pasta 'IdentificadorMaquina.txt'
    if(!(Test-Path -LiteralPath $idLocal)){
        $tmp=Join-Path $Pasta ([IO.Path]::GetRandomFileName())
        try{
            [IO.File]::WriteAllText($tmp,('ID-'+[guid]::NewGuid().ToString('N')))
            try{[IO.File]::Move($tmp,$idLocal)}
            catch [IO.IOException]{if(![IO.File]::Exists($idLocal)){throw}}
        }finally{[IO.File]::Delete($tmp)}
    }
    $id=[IO.File]::ReadAllText($idLocal).Trim()
    if($id -notmatch '^ID-[a-f0-9]{32}$'){throw 'Identificador local invalido. Verifique IdentificadorMaquina.txt.'}
    return $id
}

function Send-Relatorio([string]$Caminho,[string]$Nome,[string]$Serie,[int]$Limite=60) {
    $Serie = $Serie.Trim()
    if (!(Testar-Serie $Serie)) {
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
        $auth = Invoke-RestMethod -Uri 'https://api.backblazeb2.com/b2api/v4/b2_authorize_account' -Headers @{Authorization="Basic $basic"} -TimeoutSec ([math]::Min(30,$Limite))
        $permitido = [string]$auth.apiInfo.storageApi.allowed.namePrefix
        if (!$objeto.StartsWith($permitido,[StringComparison]::Ordinal)) {
            Write-Warning "A chave exige o prefixo '$permitido'. Pasta configurada: '$prefixo'."
            $etapa = 'validacao do prefixo'
            throw 'Prefixo incompatível'
        }
        $etapa = 'acesso ao bucket'
        $url = "$($auth.apiInfo.storageApi.apiUrl)/b2api/v4/b2_get_upload_url?bucketId=$BucketId"
        $dest = Invoke-RestMethod -Uri $url -Headers @{Authorization=$auth.authorizationToken} -TimeoutSec ([math]::Min(30,$Limite))
        $etapa = 'envio'
        $hash = (Get-FileHash -LiteralPath $Caminho -Algorithm SHA1).Hash.ToLowerInvariant()
        $headers = @{Authorization=$dest.authorizationToken; 'X-Bz-File-Name'=$codificado; 'X-Bz-Content-Sha1'=$hash}
        $res = Invoke-RestMethod -Method Post -Uri $dest.uploadUrl -Headers $headers -InFile $Caminho -ContentType 'application/json' -TimeoutSec $Limite
        if ($res.contentSha1 -ne $hash -or $res.fileName -cne $objeto) { throw 'Resposta inesperada' }
    } catch {
        $status = $_.Exception.Response.StatusCode
        if ($status) { $status = " HTTP $([int]$status) ($status)." }
        throw "Falha na etapa de $etapa do B2. Copia local preservada.$status"
    }
}


function Get-ModulosMemoria {
    $tipos=@{
        17='SDRAM';18='SGRAM';19='RDRAM';20='DDR';21='DDR2';22='DDR2 FB-DIMM'
        24='DDR3';25='FBD2';26='DDR4';27='LPDDR';28='LPDDR2';29='LPDDR3'
        30='LPDDR4';32='HBM';33='HBM2';34='DDR5';35='LPDDR5';36='HBM3'
    }
    try{
        $modulos=@(Get-CimInstance -ClassName Win32_PhysicalMemory -Property DeviceLocator,SMBIOSMemoryType,MemoryType,Speed,ConfiguredClockSpeed -OperationTimeoutSec 10 -ErrorAction Stop)
    }catch{return}
    foreach($m in $modulos){
        $codigo=[int]$m.SMBIOSMemoryType
        if($codigo -le 2){$codigo=[int]$m.MemoryType}
        $tipo=$tipos[$codigo]
        if(!$tipo){$tipo='Indisponivel'}
        [ordered]@{
            Slot=$m.DeviceLocator
            Tipo=$tipo
            VelocidadeNominalMTs=if($m.Speed -gt 0 -and $m.Speed -notin 65535,4294967295){$m.Speed}else{$null}
            VelocidadeConfiguradaMTs=if($m.ConfiguredClockSpeed -gt 0 -and $m.ConfiguredClockSpeed -notin 65535,4294967295){$m.ConfiguredClockSpeed}else{$null}
        }
    }
}

function Get-DiscosFisicos {
    try{
        $lista=@(Get-PhysicalDisk -ErrorAction Stop)
        foreach($d in $lista){
            $tipo=[string]$d.MediaType
            $interface=[string]$d.BusType
            if($tipo -notin 'SSD','HDD','SCM'){$tipo='Indisponivel'}
            if(!$interface -or $interface -eq 'Unknown'){$interface='Indisponivel'}
            $saude=switch([string]$d.HealthStatus){
                'Healthy' {'Saudavel'}
                'Warning' {'Alerta'}
                'Unhealthy' {'Nao saudavel'}
                default {'Indisponivel'}
            }
            [ordered]@{Id=[string]$d.DeviceId;Modelo=$d.FriendlyName;Tipo=$tipo;Interface=$interface;Saude=$saude}
        }
    }catch{return}
}

function Get-SaudeBaterias {
    $fontes=@()
    $estado='Indisponivel'
    try{
        $base=@(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -OperationTimeoutSec 8 -ErrorAction Stop)
        $atuais=@(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -OperationTimeoutSec 8 -ErrorAction Stop)
        foreach($b in $base){
            $par=$atuais | Where-Object {$_.InstanceName -eq $b.InstanceName} | Select-Object -First 1
            $fontes+=@{Original=$b.DesignedCapacity;Atual=$par.FullChargedCapacity}
        }
    }catch{}
    if(!$fontes.Count -or ($fontes.Count -eq 1 -and (!$fontes[0].Original -or !$fontes[0].Atual))){
        try{
            $alternativa=@(Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 8 -ErrorAction Stop)
            if(!$alternativa.Count -and !$fontes.Count){$estado='Sem bateria detectada'}
            if($alternativa.Count){
                $fontes=@(foreach($b in $alternativa){@{Original=$b.DesignCapacity;Atual=$b.FullChargeCapacity}})
            }
        }catch{}
    }
    # Alguns drivers retornam apenas a capacidade atual via WMI.
    if($estado -ne 'Sem bateria detectada' -and (!$fontes.Count -or @($fontes | Where-Object {!$_.Original -or !$_.Atual -or $_.Original -eq [uint32]::MaxValue -or $_.Atual -eq [uint32]::MaxValue}).Count)){
        $rel=Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
        try{
            & "$env:SystemRoot\System32\powercfg.exe" /batteryreport /xml /output $rel 2>$null | Out-Null
            if($LASTEXITCODE -eq 0 -and [IO.File]::Exists($rel)){
                $xml=[xml][IO.File]::ReadAllText($rel)
                $alternativa=@(foreach($bat in $xml.SelectNodes("//*[local-name()='Batteries']/*[local-name()='Battery']")){
                    $original=$bat.SelectSingleNode("*[local-name()='DesignCapacity']")
                    $atual=$bat.SelectSingleNode("*[local-name()='FullChargeCapacity']")
                    @{Original=[double]$original.InnerText;Atual=[double]$atual.InnerText}
                })
                if($alternativa.Count -and $alternativa.Count -ge $fontes.Count){$fontes=$alternativa}
            }
        }catch{}finally{Remove-Item -LiteralPath $rel -Force -ErrorAction SilentlyContinue}
    }
    $itens=@(foreach($f in $fontes){
        $pct=$null
        if($f.Original -gt 0 -and $f.Atual -gt 0 -and $f.Original -lt [uint32]::MaxValue -and $f.Atual -lt [uint32]::MaxValue){
            $pct=[math]::Round(100.0*$f.Atual/$f.Original,1)
        }
        [ordered]@{SaudePercentual=$pct}
    })
    if($itens.Count){$estado='Detectada'}
    [ordered]@{Estado=$estado;Baterias=$itens}
}

function Get-AdaptadoresVideo {
    # DXGI fornece VRAM de 64 bits e o identificador dos contadores desta inicializacao.
    try{
        if(!('Monitoramento.Video' -as [type])){
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace Monitoramento {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct Desc {
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string Name;
        public uint Vendor, Device, Subsystem, Revision;
        public UIntPtr Dedicated, SystemMemory, Shared;
        public uint Low, High, Flags;
    }
    [ComImport, Guid("770aae78-f26f-4dba-a829-253c83d1b387"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Factory {
        void SetPrivateData(); void SetPrivateDataInterface(); void GetPrivateData(); void GetParent();
        void EnumAdapters(); void MakeWindowAssociation(); void GetWindowAssociation();
        void CreateSwapChain(); void CreateSoftwareAdapter();
        [PreserveSig] int EnumAdapters1(uint index, out Adapter adapter);
    }
    [ComImport, Guid("29038f61-3839-4626-91fd-086879011a05"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Adapter {
        void SetPrivateData(); void SetPrivateDataInterface(); void GetPrivateData(); void GetParent();
        void EnumOutputs(); void GetDesc(); void CheckInterfaceSupport();
        [PreserveSig] int GetDesc1(out Desc desc);
    }
    public static class Video {
        [DllImport("dxgi.dll",ExactSpelling=true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        static extern int CreateDXGIFactory1(ref Guid iid, out Factory factory);
        public static Desc[] List() {
            Guid iid=typeof(Factory).GUID;
            Factory f;
            Marshal.ThrowExceptionForHR(CreateDXGIFactory1(ref iid,out f));
            var result=new List<Desc>();
            try {
                Adapter a;
                for(uint i=0; f.EnumAdapters1(i,out a)==0; i++){
                    try {
                        Desc d;
                        if(a.GetDesc1(out d)==0 && (d.Flags & 2)==0) result.Add(d);
                    } finally {Marshal.ReleaseComObject(a);}
                }
            } finally {Marshal.ReleaseComObject(f);}
            return result.ToArray();
        }
    }
}
'@
        }
        $placas=@([Monitoramento.Video]::List())
    }catch{$placas=@()}
    try{$drivers=@(Get-CimInstance Win32_VideoController -OperationTimeoutSec 10 -ErrorAction Stop)}catch{$drivers=@()}
    foreach($g in $placas){
        $pci='PCI\VEN_{0:X4}&DEV_{1:X4}' -f $g.Vendor,$g.Device
        $pares=@($drivers | Where-Object {$_.PNPDeviceID -like "$pci&*"})
        $versoes=@($pares | Select-Object -ExpandProperty DriverVersion -Unique)
        $bytesVideo=$g.Dedicated.ToUInt64()
        if($pares.Count -eq 1){
            try{
                $chave=Get-ItemPropertyValue -LiteralPath ("HKLM:\SYSTEM\CurrentControlSet\Enum\"+$pares[0].PNPDeviceID) -Name Driver -ErrorAction Stop
                if($chave -match '^\{4d36e968-e325-11ce-bfc1-08002be10318\}\\\d{4}$'){
                    $cap=Get-ItemPropertyValue -LiteralPath ("HKLM:\SYSTEM\CurrentControlSet\Control\Class\"+$chave) -Name 'HardwareInformation.qwMemorySize' -ErrorAction Stop
                    if($cap -is [long] -and $cap -gt 0){$bytesVideo=$cap}
                }
            }catch{}
        }
        [ordered]@{
            Id='0x{0:X8}_0x{1:X8}' -f $g.High,$g.Low
            Modelo=$g.Name
            VramDedicadaGiB=[math]::Round($bytesVideo/1GB,3)
            VersaoDriver=if($versoes.Count -eq 1){$versoes[0]}else{$null}
        }
    }
    if(!$placas.Count){
        foreach($d in $drivers){
            [ordered]@{Id=$null;Modelo=$d.Name;VramDedicadaGiB=$null;VersaoDriver=$d.DriverVersion}
        }
    }
}

function Get-UsoVideo($placas){
    $motores=@{}
    $picos=@{}
    if(@($placas | Where-Object {$_.Id}).Count){
        try{
            $amostras=Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -OperationTimeoutSec 10 -ErrorAction Stop
            foreach($a in $amostras){
                if($null -eq $a.UtilizationPercentage -or $a.Name -notmatch '_luid_(0x[0-9a-f]+_0x[0-9a-f]+)_(phys_\d+_eng_\d+)_'){continue}
                $id=$Matches[1]
                $motor=$id+'_'+$Matches[2]
                $motores[$motor]+=[double]$a.UtilizationPercentage
                # Soma por mecanismo e usa o mais ocupado para representar a GPU.
                $picos[$id]=[math]::Max([double]$picos[$id],[double]$motores[$motor])
            }
        }catch{$picos=@{}}
    }
    foreach($g in $placas){
        $uso=$null
        if($g.Id -and $picos.ContainsKey($g.Id)){$uso=[math]::Min(100.0,$picos[$g.Id])}
        [ordered]@{Id=$g.Id;Modelo=$g.Modelo;UsoPercentual=$uso}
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
        Versao=if($win.DisplayVersion){$win.DisplayVersion}else{$win.ReleaseId}
        Build="$($so.Version).$($win.UBR)"
        InstalacaoSO=$so.InstallDate.ToString('o')
        UltimaInicializacao=$so.LastBootUpTime.ToString('o')
        Fabricante=$pc.Manufacturer
        Modelo=$pc.Model
        GPUs=@(Get-AdaptadoresVideo)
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

function ConvertTo-BateriaAtual($status){
    $r=[ordered]@{CargaPercentual=$null;ConectadaTomada=$null;Estado='Indisponivel';AutonomiaMinutos=$null}
    if($null -eq $status){return $r}
    $flags=[int]$status.BatteryChargeStatus
    if($flags -eq 255){return $r}
    if($flags -band 128){$r.Estado='Sem bateria';return $r}
    $energia=[int]$status.PowerLineStatus
    $fracao=$status.BatteryLifePercent
    if($null -ne $fracao -and $fracao -ge 0 -and $fracao -le 1){
        $r.CargaPercentual=[int][math]::Round(100.0*$fracao)
    }
    if($energia -in 0,1){$r.ConectadaTomada=($energia -eq 1)}
    if($flags -band 8){$r.Estado='Carregando'}
    elseif($energia -eq 0){
        $r.Estado='Descarregando'
        $segundos=$status.BatteryLifeRemaining
        if($null -ne $segundos -and $segundos -ge 0){
            $r.AutonomiaMinutos=[int][math]::Floor($segundos/60.0)
        }
    }elseif($energia -eq 1){
        $r.Estado=if($r.CargaPercentual -eq 100){'Carregada'}else{'Na tomada sem carregar'}
    }
    return $r
}

function Get-BateriaAtual {
    try{
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        return ConvertTo-BateriaAtual ([System.Windows.Forms.SystemInformation]::PowerStatus)
    }catch{return ConvertTo-BateriaAtual $null}
}

function Get-IPsMonitoramento {
    $ips=@()
    try{$ips=@(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True'|ForEach-Object {$_.IPAddress}|Where-Object {$_})}catch{}
    $publico=$null
    try{$publico=([ipaddress](Invoke-RestMethod -Uri 'https://api.ipify.org?format=json' -TimeoutSec 8).ip).ToString()}catch{}
    return [ordered]@{IpPublico=$publico;IPsLocais=$ips}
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
    $livre=$so.FreePhysicalMemory*1KB
    $total=$pc.TotalPhysicalMemory
    [ordered]@{
        CpuUsoPercentual=$cpu
        MemoriaLivreGiB=[math]::Round($livre/1GB,2)
        MemoriaUsadaGiB=[math]::Round(($total-$livre)/1GB,2)
        MemoriaUsoPercentual=[math]::Round(100*(1-$livre/$total),1)
        Discos=$discos
        BateriaAtual=Get-BateriaAtual
        TempoLigadoSegundos=[math]::Floor(((Get-Date)-$so.LastBootUpTime).TotalSeconds)
    }
}

function Testar-AtualizacaoPendente {
    $marca=Join-Path $Pasta 'Atualizacao.pendente'
    if($Atualizado -or ($Modo -ne 'Inicializacao' -and !(Test-Path -LiteralPath $marca))){return}
    $resultado=Atualizar-Monitoramento
    if($resultado.StartsWith('[SUCESSO]')){
        if(Test-Path -LiteralPath $marca){Remove-Item -LiteralPath $marca -ErrorAction SilentlyContinue}
    }else{
        Salvar-Texto $marca 'Pendente'
    }
    return $resultado
}

function Limpar-EnvioConfirmado([string]$recibo){
    $nomeJson=[IO.Path]::GetFileNameWithoutExtension($recibo)
    if($nomeJson -notmatch '^[^\\/:*?"<>|]+-\d{8}-\d{9}Z\.json$'){return}
    try{
        [IO.File]::Delete((Join-Path $Pasta $nomeJson))
        [IO.File]::Delete($recibo)
    }catch{
        "[AVISO] Envio confirmado. Limpeza local pendente de $nomeJson"
    }
}

function Finalizar-Envio([string]$marcaEnvio){
    if([IO.Path]::GetFileName($marcaEnvio) -eq 'inicializacao.json.pendente'){
        Remove-Item -LiteralPath $marcaEnvio
        return
    }
    $recibo=[IO.Path]::ChangeExtension($marcaEnvio,'enviado')
    [IO.File]::Move($marcaEnvio,$recibo)
    Limpar-EnvioConfirmado $recibo
}

function Enviar-Pendencias([string]$Fila,[string]$Atual,[string]$idAtual,[string]$hostAtual){
    $tempo=[Diagnostics.Stopwatch]::StartNew()
    Get-ChildItem -LiteralPath $Fila -File -Filter '*.json.enviado' | ForEach-Object {
        if($_.BaseName -ne $Atual){Limpar-EnvioConfirmado $_.FullName}
    }
    $itens=Get-ChildItem -LiteralPath $Fila -File -Filter '*.pendente' |
        Where-Object {$_.BaseName -ne $Atual -and $_.BaseName -match '^(inicializacao|[a-zA-Z0-9_.-]+-\d{8}-\d{9}Z)\.json$'} |
        Sort-Object @{Expression={$_.BaseName -ne 'inicializacao.json'}},LastWriteTimeUtc,Name | Select-Object -First 5
    foreach($item in $itens){
        if($tempo.Elapsed.TotalSeconds -ge 25){break}
        $nomeAnterior=$item.BaseName
        $origem=Join-Path $Pasta $nomeAnterior
        $trava=$null
        try{
            if($nomeAnterior -eq 'inicializacao.json'){
                $trava=[IO.File]::Open((Join-Path $Fila 'inicio.lock'),'OpenOrCreate','ReadWrite','None')
                if(!(Test-Path -LiteralPath $item.FullName)){continue}
            }
            $antigo=Get-Content -LiteralPath $origem -Raw -Encoding UTF8 | ConvertFrom-Json
            if(!$antigo.Coleta){throw 'JSON invalido'}
            $destinoAnterior=$antigo.NumeroSerie
            if(!(Testar-Serie $destinoAnterior)){
                if(!$hostAtual -or $antigo.Hostname -ne $hostAtual){throw 'Maquina pendente divergente'}
                $destinoAnterior=$idAtual
            }
            Send-Relatorio $origem $nomeAnterior $destinoAnterior 10
            Finalizar-Envio $item.FullName
            "[SUCESSO] Reenvio de $nomeAnterior"
        }catch{
            "[AVISO] Reenvio pendente de $nomeAnterior"
            if($_.Exception.Message -like 'Falha na etapa de *'){$item.LastWriteTimeUtc=[datetime]::UtcNow;break}
            if($trava -or $nomeAnterior -ne 'inicializacao.json'){$item.LastWriteTimeUtc=[datetime]::UtcNow}
        }finally{if($trava){$trava.Dispose()}}
    }
}

function Publicar-Coleta($dados,[string]$nome){
    $fila=Join-Path $Pasta 'Pendencias'
    [void][IO.Directory]::CreateDirectory($fila)
    $arquivo=Join-Path $Pasta $nome
    $marca=Join-Path $fila "$nome.pendente"
    $trava=$null
    try{
        if($Modo -eq 'Inicializacao'){
            $espera=[Diagnostics.Stopwatch]::StartNew()
            while(!$trava){
                try{$trava=[IO.File]::Open((Join-Path $fila 'inicio.lock'),'OpenOrCreate','ReadWrite','None')}
                catch [IO.IOException]{
                    if($espera.Elapsed.TotalSeconds -gt 35){throw}
                    Start-Sleep -Milliseconds 500
                }
            }
        }
        $idAtual=Get-IdentificadorMaquina $dados.NumeroSerie
        if(!(Testar-Serie $dados.NumeroSerie)){
            $dados.IdentificadorMaquina=$idAtual
            '[AVISO] Serie da BIOS indisponivel. Usando identificador local persistente.'
        }
        Salvar-Texto $arquivo ($dados|ConvertTo-Json -Depth 6)
        Salvar-Texto $marca 'Pendente'
        '[SUCESSO] JSON local'
        if($Modo -eq 'Sessao'){
            try{Enviar-Pendencias $fila $nome $idAtual $dados.Hostname}
            catch{'[AVISO] Falha ao processar fila. Mantida para nova tentativa.'}
        }
        Send-Relatorio $arquivo $nome $idAtual
        Finalizar-Envio $marca
        '[SUCESSO] Envio e verificacao no Backblaze B2'
    }finally{if($trava){$trava.Dispose()}}
}

function Invoke-Coleta {
    $pc=Get-CimInstance Win32_ComputerSystem
    if($Modo -eq 'Sessao' -and [string]::IsNullOrWhiteSpace($pc.UserName)){
        return '[IGNORADO] Sem usuario conectado ao console. Nenhuma coleta ou envio.'
    }
    $resultado=Testar-AtualizacaoPendente
    if($resultado){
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
    if(!$fixos -or $null -eq $fixos.GPUs -or $fixos.Hostname -ne $pc.Name -or [datetime]$fixos.UltimaInicializacao -ne $so.LastBootUpTime){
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
    $rede=Get-IPsMonitoramento
    $dados.IpPublico=$rede.IpPublico
    $dados.IPsLocais=$rede.IPsLocais
    if($Modo -eq 'Inicializacao'){
        foreach($campo in 'IpPublico','IPsLocais'){
            if($dados[$campo]){"[SUCESSO] $campo"}
            else{"[AVISO] $campo indisponivel na inicializacao"}
        }
    }
    $variaveis=Get-Dinamicos $so $pc
    $variaveis.UsoGPUs=@(Get-UsoVideo $fixos.GPUs)
    if($Modo -eq 'Inicializacao'){
        # Atualizar a unidade do Windows sem descartar as outras unidades do inventario.
        if($variaveis.Discos.Count){
            $outras=@($fixos.Discos | Where-Object {$_.Unidade -ne $so.SystemDrive})
            $variaveis.Discos=@($variaveis.Discos)+$outras
        }else{
            $variaveis.Remove('Discos')
            '[AVISO] Uso da unidade do Windows indisponivel'
        }
    }
    foreach($campo in $variaveis.Keys){$dados[$campo]=$variaveis[$campo]}
    if($Modo -eq 'Sessao'){
        if((Get-CimInstance Win32_ComputerSystem).UserName -ne $pc.UserName){
            return '[IGNORADO] Sessao alterada durante a coleta.'
        }
        $dados.UsuarioConsole=$pc.UserName
        foreach($campo in 'CpuUsoPercentual','MemoriaUsoPercentual','Discos','UsuarioConsole','IpPublico','IPsLocais'){
            if($null -ne $dados[$campo] -and @($dados[$campo]).Count){"[SUCESSO] $campo"}
            else{"[FALHA] $campo";$script:parcial=$true}
        }
    }
    if($Modo -eq 'Inicializacao'){
        $dados.ModulosMemoria=@(Get-ModulosMemoria)
        if(!$dados.ModulosMemoria.Count){'[AVISO] Dados dos modulos de memoria indisponiveis'}
        $dados.DiscosFisicos=@(Get-DiscosFisicos)
        if(!$dados.DiscosFisicos.Count){'[AVISO] Discos fisicos indisponiveis'}
        $dados.Bateria=Get-SaudeBaterias
        if($dados.Bateria.Estado -eq 'Indisponivel'){'[AVISO] Dados de bateria indisponiveis'}
    }
    $agora=Get-Date
    $dados.Coleta=$agora.ToString('o')
    $nome=if($Modo -eq 'Inicializacao'){'inicializacao.json'}else{"$($pc.Name)-$($agora.ToUniversalTime().ToString('yyyyMMdd-HHmmssfff'))Z.json"}
    Publicar-Coleta $dados $nome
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
