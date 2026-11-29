#!/usr/bin/env php
<?php
// Prepare only a fresh destination; archive extraction remains an explicit operator step.
function refuse(string $message): never { fwrite(STDERR, $message . "\n"); exit(1); }
function command(array $argv): void {
    $p = proc_open($argv, [0=>['file','/dev/null','r'],1=>['file','/dev/null','w'],2=>STDERR], $pipes);
    if (!is_resource($p) || proc_close($p) !== 0) refuse('Btrfs restore operation failed; retain the target and state for inspection.');
}
if (count($argv)!==4 || !in_array($argv[1], ['--prepare','--seal'], true)) refuse('Usage: restore-docker-btrfs.php --prepare|--seal manifest.json /fresh/absolute/docker-target');
[$script,$mode,$manifest,$target]=$argv;
if (!is_file($manifest) || is_link($manifest) || filesize($manifest)>16777216) refuse('Invalid bounded manifest.');
try { $data=json_decode(file_get_contents($manifest),true,512,JSON_THROW_ON_ERROR); }
catch (Throwable $e) { refuse('Invalid manifest JSON.'); }
if (($data['schema']??null)!==1 || !is_array($data['subvolumes']??null) || count($data['subvolumes'])>100000) refuse('Unsupported subvolume manifest.');
$rows=$data['subvolumes']; $seen=[];
foreach ($rows as $row) {
    $path=$row['path']??null;
    if (!is_string($path) || $path==='' || str_contains($path,"\0") || !is_bool($row['readonly']??null)) refuse('Invalid subvolume entry.');
    if ($path!=='.' && (str_starts_with($path,'/') || array_intersect(explode('/',$path),['','..','.']))) refuse('Unsafe relative subvolume path.');
    if (isset($seen[$path])) refuse('Duplicate subvolume path.');
    $seen[$path]=true;
}
usort($rows,fn($a,$b)=>substr_count($a['path'],'/')<=>substr_count($b['path'],'/') ?: strcmp($a['path'],$b['path']));
if (!str_starts_with($target,'/') || basename($target)==='.' || basename($target)==='..' || realpath(dirname($target))!==dirname($target)) refuse('Target parent must be an existing canonical directory.');
$state=$target.'.unbackup-btrfs-restore.json'; $hash=hash_file('sha256',$manifest);
if ($mode==='--prepare') {
    if (file_exists($target) || is_link($target) || file_exists($state) || is_link($state)) refuse('Refusing existing target or restore state.');
    // The sidecar proves which fresh target this operation created; never delete on failure.
    $handle=fopen($state,'x'); if (!$handle) refuse('Cannot create exclusive restore state.');
    chmod($state,0600);
    fwrite($handle,json_encode(['manifest_sha256'=>$hash,'target'=>$target,'stage'=>'preparing'],JSON_THROW_ON_ERROR)); fclose($handle);
    if (isset($seen['.'])) command(['btrfs','subvolume','create',$target]);
    elseif (!mkdir($target,0700)) refuse('Cannot create fresh target.');
    foreach ($rows as $row) {
        if ($row['path']==='.') continue;
        $path=$target.'/'.$row['path'];
        if (!is_dir(dirname($path)) && !mkdir(dirname($path),0700,true)) refuse('Cannot create subvolume parent.');
        if (file_exists($path) || is_link($path)) refuse('Unexpected existing subvolume target.');
        command(['btrfs','subvolume','create',$path]);
    }
    file_put_contents($state,json_encode(['manifest_sha256'=>$hash,'target'=>$target,'stage'=>'prepared'],JSON_THROW_ON_ERROR),LOCK_EX);
    echo "Subvolumes prepared; extract the trusted archive into the matching root, then run --seal.\n";
} else {
    if (!is_file($state) || is_link($state)) refuse('Missing exclusive restore state.');
    $proof=json_decode(file_get_contents($state),true);
    if (($proof['manifest_sha256']??'')!==$hash || ($proof['target']??'')!==$target || !in_array($proof['stage']??'', ['prepared','sealed'],true)) refuse('Restore state does not match this manifest and target.');
    foreach ($rows as $row) {
        $path=$row['path']==='.'?$target:$target.'/'.$row['path'];
        if (realpath($path)!==$path || is_link($path)) refuse('Restored topology contains an unexpected path or symlink.');
        command(['btrfs','subvolume','show',$path]);
    }
    foreach (array_reverse($rows) as $row) {
        $path=$row['path']==='.'?$target:$target.'/'.$row['path'];
        command(['btrfs','property','set','-ts',$path,'ro',$row['readonly']?'true':'false']);
    }
    $proof['stage']='sealed';file_put_contents($state,json_encode($proof,JSON_THROW_ON_ERROR),LOCK_EX);
    echo "Original subvolume read-only flags restored; no source or backup was deleted.\n";
}
