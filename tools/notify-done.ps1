param(
    [string]$Title = 'Claude Code',
    [string]$Message = '',
    [string]$PopupData
)

$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'focus-terminal.log'
function Write-NotificationLog([string]$Text) {
    Add-Content -LiteralPath $log -Encoding UTF8 -Value ('{0:HH:mm:ss.fff} [popup] {1}' -f (Get-Date), $Text)
}

try {
    . (Join-Path $PSScriptRoot 'terminal-util.ps1')
    if (!$PopupData) {
        $target = Get-ClaudeTerminalTab
        $shell = if ($target) { Get-Process -Id $target.ShellPid -ErrorAction SilentlyContinue }
        $data = @{
            Title = $Title
            Message = $Message
            ShellId = if ($shell) { $shell.Id } else { 0 }
            ShellStarted = if ($shell) { $shell.StartTime.ToFileTimeUtc().ToString() } else { '' }
        }
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($data | ConvertTo-Json -Compress)))
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -PopupData {1}' -f $PSCommandPath, $encoded
        Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden
        return
    }

    $data = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($PopupData)) | ConvertFrom-Json
    Add-Type -AssemblyName PresentationFramework
    $layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude Code" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" Width="386" SizeToContent="Height" ResizeMode="NoResize"
        ShowInTaskbar="False" ShowActivated="False" Topmost="True"
        FontFamily="Segoe UI, Microsoft YaHei UI" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Surface" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="14">
                            <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Surface" Property="Background" Value="#383632"/>
                                <Setter TargetName="Surface" Property="BorderBrush" Value="#AC7560"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Surface" Property="Background" Value="#48413B"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Grid Margin="16">
        <Button Name="OpenTerminal" Background="#252422" BorderBrush="#494640" BorderThickness="1"
                AutomationProperties.Name="返回 Claude 终端">
            <Button.Effect>
                <DropShadowEffect BlurRadius="16" ShadowDepth="4" Direction="270" Opacity="0.35"/>
            </Button.Effect>
            <Grid Margin="18,17,18,18">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Canvas Width="44" Height="32" VerticalAlignment="Center">
                    <Path Fill="#F39773" Data="M4,0 H40 V12 H44 V20 H40 V24 H36 V32 H32 V24 H28 V32 H24 V24 H20 V32 H16 V24 H12 V32 H8 V24 H4 V20 H0 V12 H4 Z"/>
                    <Path Fill="#252422" Data="M10,8 H14 V16 H10 Z M30,8 H34 V16 H30 Z"/>
                </Canvas>
                <StackPanel Grid.Column="1" Margin="15,0,6,0" VerticalAlignment="Top">
                    <TextBlock Name="Heading" FontSize="16" FontWeight="SemiBold" Foreground="#FFF9F0"
                               TextTrimming="CharacterEllipsis"/>
                    <StackPanel Orientation="Horizontal" Margin="0,7,0,0" Name="Status">
                        <Path Stroke="#8ED7AF" StrokeThickness="1.8" StrokeLineJoin="Round" StrokeStartLineCap="Round"
                              StrokeEndLineCap="Round" Data="M1,5 L5,9 L12,1" VerticalAlignment="Center" Margin="1,0,7,0"/>
                        <TextBlock Text="任务已完成" FontSize="13" Foreground="#D8D4CB"/>
                    </StackPanel>
                </StackPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Bottom" Margin="0,0,0,1">
                    <TextBlock Text="返回终端" FontSize="12" Foreground="#FFAB87"/>
                    <Path Stroke="#FFAB87" StrokeThickness="1.4" Data="M1,10 L10,1 M2,1 H10 V9"
                          VerticalAlignment="Center" Margin="6,1,1,0"/>
                </StackPanel>
                <TextBlock Name="Detail" Grid.Column="1" Grid.ColumnSpan="2" Margin="15,30,0,26"
                           TextWrapping="Wrap" Foreground="#D8D4CB" FontSize="13" Visibility="Collapsed"/>
            </Grid>
        </Button>
        <Button Name="Dismiss" Width="26" Height="26" Background="Transparent"
                HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,8,8,0"
                BorderThickness="0" AutomationProperties.Name="关闭通知" IsCancel="True">
            <Path HorizontalAlignment="Center" Stroke="#B8B3AB" StrokeThickness="1.4" Data="M0,0 L9,9 M0,9 L9,0"/>
        </Button>
    </Grid>
</Window>
'@
    $window = [Windows.Markup.XamlReader]::Parse($layout)
    $button = $window.FindName('OpenTerminal')
    $window.FindName('Heading').Text = $data.Title
    if ($data.Message) {
        $window.FindName('Status').Visibility = 'Collapsed'
        $detail = $window.FindName('Detail')
        $detail.Text = $data.Message
        $detail.Visibility = 'Visible'
    }
    $area = [Windows.SystemParameters]::WorkArea
    $window.Content.Measure([Windows.Size]::new($window.Width, [double]::PositiveInfinity))
    $window.Left = $area.Right - $window.Width
    $window.Top = $area.Bottom - $window.Content.DesiredSize.Height
    $window.Add_ContentRendered({
        Write-NotificationLog "shown shell=$($data.ShellId)"
    })

    $button.Add_Click({
        try {
            $shell = if ($data.ShellId -gt 0) { Get-Process -Id $data.ShellId -ErrorAction SilentlyContinue }
            if ($shell -and $shell.StartTime.ToFileTimeUtc().ToString() -eq $data.ShellStarted) {
                $handle = Get-TabHwnd $shell.Id
                if (Test-Hwnd $handle) {
                    Write-NotificationLog "clicked shell=$($shell.Id) success=$(Focus-Hwnd $handle)"
                    return
                }
            }
            Write-NotificationLog 'clicked target unavailable'
        } catch {
            Write-NotificationLog "click error: $_"
        } finally {
            $window.Close()
        }
    })
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds(30)
    $timer.Add_Tick({ $timer.Stop(); $window.Close() })
    $window.Add_Closed({ $timer.Stop() })
    $timer.Start()
    [void]$window.ShowDialog()
} catch {
    Write-NotificationLog "error: $_"
    throw
}
