# The application catalogue: winget IDs per profile (ADR-016: latest stable, never pinned).
# Import-PowerShellDataFile does not preserve [ordered], so Order is the catalogue order.
# An entry may set Scope = 'user' | 'machine'; absent means no --scope. Browsers never
# set one: an app the operator installed by hand is adopted, never duplicated.
# An entry may set Source = 'msstore' (Microsoft Store product Id); absent means the
# winget community source. msstore is for MSIX packages that declare services, which
# need an elevated deployment from the winget source but not from the Store (ADR-023).
# A Store entry also sets WingetId: the winget-source id `winget export` lists the same
# app under, so the verify drift line counts it as declared.
@{
    Default = @('core', 'dev', 'security', 'productivity', 'backup')
    DefaultCap = 40
    Order = @('core', 'dev', 'security', 'productivity', 'backup', 'productivity-extra', 'local-llm', 'local-media', 'lab')
    Profiles = @{
        core = @(
            @{ Id = 'Microsoft.WindowsTerminal'; Name = 'Windows Terminal' }
            @{ Id = 'Microsoft.PowerShell'; Name = 'PowerShell' }
            @{ Id = 'Git.Git'; Name = 'Git' }
            @{ Id = 'twpayne.chezmoi'; Name = 'chezmoi'; Scope = 'user' }
        )
        dev = @(
            @{ Id = 'Microsoft.VisualStudioCode'; Name = 'Visual Studio Code' }
            @{ Id = 'ZedIndustries.Zed'; Name = 'Zed' }
        )
        security = @(
            @{ Id = 'Bitwarden.Bitwarden'; Name = 'Bitwarden' }
            @{ Id = 'Henry++.simplewall'; Name = 'simplewall' }
        )
        productivity = @(
            @{ Id = 'Obsidian.Obsidian'; Name = 'Obsidian' }
            @{ Id = 'Microsoft.PowerToys'; Name = 'PowerToys' }
        )
        backup = @(
            @{ Id = 'restic.restic'; Name = 'restic' }
            @{ Id = 'Rclone.Rclone'; Name = 'rclone' }
        )
        'productivity-extra' = @(
            @{ Id = 'Google.Chrome'; Name = 'Google Chrome' }
            @{ Id = 'Mozilla.Firefox'; Name = 'Firefox' }
            @{ Id = 'SlackTechnologies.Slack'; Name = 'Slack' }
            @{ Id = 'Anthropic.Claude'; Name = 'Claude' }
            @{ Id = '9PLM9XGG6VKS'; Name = 'ChatGPT'; Source = 'msstore'; WingetId = 'OpenAI.ChatGPT' }
            @{ Id = 'OBSProject.OBSStudio'; Name = 'OBS Studio' }
            @{ Id = 'mpv.net'; Name = 'mpv.net' }
            @{ Id = 'Tailscale.Tailscale'; Name = 'Tailscale' }
            @{ Id = 'OpenVPNTechnologies.OpenVPN'; Name = 'OpenVPN' }
        )
        'local-llm' = @(
            @{ Id = 'ElementLabs.LMStudio'; Name = 'LM Studio' }
        )
        # ComfyUI as its desktop app, on Windows directly and not in WSL (ADR-036). It
        # carries its own Python and PyTorch; nothing here installs or manages either.
        'local-media' = @(
            @{ Id = 'Comfy.ComfyUI-Desktop'; Name = 'ComfyUI' }
        )
        # Hyper-V (Pro only) is a Windows feature, not a package. QEMU supplies qemu-img,
        # which converts the cloud image to the VHDX the test machine boots; the
        # package is a machine-scope installer (the winget installer manifest).
        lab = @(
            @{ Id = 'SoftwareFreedomConservancy.QEMU'; Name = 'QEMU' }
        )
    }
}
