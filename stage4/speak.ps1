$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Speech
$voice=New-Object System.Speech.Synthesis.SpeechSynthesizer
$pcm=New-Object System.IO.MemoryStream
try {
    $voice.SelectVoiceByHints([System.Speech.Synthesis.VoiceGender]::NotSet,[System.Speech.Synthesis.VoiceAge]::NotSet,0,[System.Globalization.CultureInfo]::GetCultureInfo('zh-CN'))
    $format=New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)
    $voice.SetOutputToAudioStream($pcm,$format)
    $voice.Rate=1
    $message=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine()))
    $voice.Speak($message)
    $bytes=$pcm.ToArray()
    [Console]::OpenStandardOutput().Write($bytes,0,$bytes.Length)
} finally {
    $voice.Dispose()
    $pcm.Dispose()
}
