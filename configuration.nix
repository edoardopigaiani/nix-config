# The root module: the machine itself, and whatever does not belong to one of
# the four files it imports. Boot and disks, networking, locale, the user, and
# the GUI applications that are installed but configured elsewhere or not at
# all -- and, the one terminal program that is here rather than in
# terminal.nix, the qbt-tui front end to the qBittorrent daemon below,
# because the pair is one application and splitting it over two files would
# hide that.
#
# What is deliberately NOT here:
#   - terminal.nix   foot, fish, tmux, Neovim, micro, the shell tools that
#                    go with them (direnv, zoxide), the terminal fonts, and
#                    the colourschemes for the editors -- Zed's included,
#                    though Zed itself is installed from here
#   - nix-builds.nix what a rebuild is allowed to do to a 4-thread laptop
#   - desktop.nix    the niri session and everything that replaced GNOME
#
# The commented-out option stubs NixOS ships in this file are gone; the
# options themselves are at https://search.nixos.org/options, which is a
# better list than a stale copy of eight of them. configuration.nix(5) and
# `nixos-help` are the other two references.

{ config, pkgs, ... }:

let
  # ------------------------------------------------------------- qbt-tui
  # The interface to the qbittorrent-nox declared further down. Not a
  # second client: it holds no torrents and does no peer networking of its
  # own, it drives the running daemon over the same WebUI API a browser
  # would use.
  #
  # It needs no credentials, which is the whole point of the LocalHostAuth
  # line in that service: with none to state, there is no secret to keep out
  # of the Nix store. It does need the server URL, and has no default for
  # it -- given nothing it exits with "server.url is required" -- so the
  # wrapper below supplies it.
  #
  # A local derivation because nixpkgs has no package for it, and no TUI for
  # qBittorrent at all -- qbittorrent-cli is a non-interactive CLI, and the
  # ncurses clients in nixpkgs (rtorrent) are separate clients with their
  # own sessions. It is a small Go program with no C dependencies, so the
  # whole package is the three facts below.
  #
  # Updating it means moving version and BOTH hashes together: `version`
  # picks the tag, `hash` is the source, and `vendorHash` covers the Go
  # module set that go.mod pins. Set either hash to lib.fakeHash and the
  # failed build prints the real one. The upstream tests run during the
  # build; the ones that want a qBittorrent in Docker are behind a
  # `-tags=integration` build tag, so they stay out of it.
  qbtTui = pkgs.buildGoModule (finalAttrs: {
    pname = "qbittorrent-tui";
    version = "0.1.6";

    src = pkgs.fetchFromGitHub {
      owner = "nickvanw";
      repo = "qbittorrent-tui";
      tag = "v${finalAttrs.version}";
      hash = "sha256-dfEZr4gWZLEVeXxtj98Ektp5uhCpPT6P1/PFtBb/tu0=";
    };

    vendorHash = "sha256-S8ZOHJ+tVLLHFRllZ0iOTOiwuOVe4IL6wAfV10Olatc=";

    # The URL, read out of the service's own option so that moving the port
    # cannot leave the TUI pointed at a closed socket. In the binary rather
    # than in environment.sessionVariables, which is applied by PAM when a
    # session starts and so would not reach any shell already open at the
    # time of the rebuild -- this works immediately, and without a config
    # file in ~ that would have to be kept in step by hand.
    #
    # --set-default, not --set, so `qbt-tui --url ...` still wins and the
    # TUI can be aimed at some other qBittorrent for one run.
    #
    # 127.0.0.1 spelled out rather than "localhost": this machine's
    # /etc/hosts answers localhost with ::1 first, and the Web UI binds the
    # IPv4 address above, so every request would open a connection to ::1,
    # have it refused, and only then fall back. It does work -- Go tries
    # each address in turn -- but it is a refused connect per poll for
    # nothing, and naming the same address the service binds leaves no
    # resolver in the path at all.
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postInstall = ''
      wrapProgram $out/bin/qbt-tui \
        --set-default QBT_SERVER_URL \
          "http://127.0.0.1:${toString config.services.qbittorrent.webuiPort}"
    '';

    meta = {
      description = "Terminal UI for qBittorrent";
      homepage = "https://github.com/nickvanw/qbittorrent-tui";
      # Stated by the README and the release packaging; upstream ships no
      # LICENSE file to point at.
      license = pkgs.lib.licenses.mit;
      # The binary is qbt-tui, not qbittorrent-tui, which is what the
      # command to run is called.
      mainProgram = "qbt-tui";
    };
  });
in
{
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
    ./terminal.nix
    ./nix-builds.nix
    ./desktop.nix
  ];

  # TRIM through to the NVMe for both encrypted volumes: the root filesystem
  # (declared by hardware-configuration.nix) and the swap partition, whose
  # device node is named below. Off by default, because allowing discards
  # lets an attacker with the disk see which blocks are unused.
  boot.initrd.luks.devices = {
    "luks-8187315b-979b-4665-a691-f00ec33b0965".allowDiscards = true;
    "luks-d0394890-6673-4b1a-9c18-5c910f13aa1c" = {
      allowDiscards = true;
      device = "/dev/disk/by-uuid/d0394890-6673-4b1a-9c18-5c910f13aa1c";
    };
  };

  # Where to write the hibernation image, and where to look for it at boot.
  # Without this the kernel gets no resume= and hibernating loses the session:
  # the image is written and then never read back. systemd-boot and the
  # systemd initrd need nothing else -- the initrd already unlocks this
  # volume (above), so the device exists by the time resume is attempted.
  #
  # This is the swap signature's UUID, not the LUKS container's: the
  # container is d0394890..., and what resume needs is the swap inside it,
  # which is the /dev/mapper device. Named by UUID rather than by
  # /dev/mapper/luks-... so it does not depend on the mapper naming, but note
  # it does change if the partition is ever re-made with mkswap.
  #
  # The image fits: the partition is 8.8 GiB against 5.7 GiB of RAM. zram
  # above is a second, higher-priority swap and is irrelevant here --
  # hibernation goes to the device named here, not to the best-priority one.
  boot.resumeDevice = "/dev/disk/by-uuid/99e9858b-28b3-44ce-8f13-68d3d5f5ab05";

  # Compressed swap in RAM
  zramSwap.enable = true;

  # nh: front-end for nixos-rebuild (`nh os switch`) that shows a package diff
  # before activating. Its flake path lets it run from any directory, and it
  # picks nixosConfigurations.<hostname> by itself.
  programs.nh = {
    enable = true;
    flake = "/home/edo/Projects/nix-config";

    # Automatic cleanup of old generations; replaces nix.gc, which must stay off
    # (the nh module warns when both are enabled). Unlike nix.gc it always keeps
    # the last 5 generations, even if they are older than 14 days.
    clean = {
      enable = true;
      dates = "weekly";
      extraArgs = "--keep-since 14d --keep 5";
    };
  };
  # `, <command>` runs a program without installing it: comma asks nix-locate
  # which package provides a binary by that name, then runs it. The point is
  # that mapping -- the command is rarely the package name (strings is in
  # binutils, dig in dnsutils, lsusb in usbutils), and looking that up is the
  # actual friction on this system. The package lands in the store with no gc
  # root, so `nh clean` above sweeps it on its own and nothing accumulates.
  #
  # Which is also why it is here rather than in environment.systemPackages:
  # one-off tools do not belong in that list, and keeping them out of it is
  # what this buys.
  #
  # The module from the flake input brings two more things with it, both by
  # mkDefault so they can be overridden: programs.nix-index, which also gives
  # `nix-locate` for "which package has this file", and a replacement for
  # programs.command-not-found -- nixpkgs' version reads a channel database
  # this flake-only system does not have, so an unknown command said nothing
  # useful before.
  programs.nix-index-database.comma.enable = true;

  nix.settings.auto-optimise-store = true;
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # Limit boot menu entries (prevents the EFI partition from filling up).
  # Ten generations are plenty of way back; this was 30 during the GNOME-to-
  # niri migration, and with GNOME gone (phase 3) it is back to normal. It
  # only trims the menu: the generations themselves are collected by nh clean
  # above.
  boot.loader.systemd-boot.configurationLimit = 10;

  # Seconds the boot menu waits. 5 is systemd-boot's own default; it was 15
  # during the migration, so a GNOME generation was easy to pick. Any key
  # stops the countdown.
  boot.loader.timeout = 5;

  # Graphical boot: Plymouth shows the firmware logo and asks for the LUKS
  # passphrase graphically. This needs the systemd initrd, which is the default.
  # The settings below silence the kernel and systemd messages that would
  # otherwise print over the splash; errors (log level <= 3) still show.
  boot.plymouth.enable = true;
  boot.consoleLogLevel = 3;
  boot.initrd.verbose = false;
  boot.kernelParams = [
    "quiet"
    "udev.log_level=3"
    "rd.systemd.show_status=auto"
  ];

  # Give up on a service that does not stop after 10s instead of the default
  # 90s, so a hung unit cannot stall shutdown or reboot for a minute and a half.
  systemd.settings.Manager.DefaultTimeoutStopSec = "10s";

  # Firmware updates
  services.fwupd.enable = true;

  # Use the systemd-boot EFI boot loader.
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Use latest kernel.
  boot.kernelPackages = pkgs.linuxPackages_latest;

  networking.hostName = "x395";
  networking.networkmanager.enable = true;

  # Tailscale: the only way into the homelab from outside the house.
  services.tailscale = {
    enable = true;
    # Opens UDP 41641 so peers can connect directly instead of going through
    # a DERP relay.
    openFirewall = true;
    extraSetFlags = [
      # Lets edo run `tailscale up`/`status`/`down` without sudo.
      "--operator=edo"
      # Blocks every incoming connection from the tailnet: this laptop only
      # connects out to the homelab, so if another tailnet device is
      # compromised it cannot reach this one. Outgoing traffic is unaffected;
      # receiving files with Taildrop stops working.
      # `tailscale set` persists in tailscaled's state, so removing this line
      # is not enough to undo it: run `tailscale set --shields-up=false`.
      "--shields-up"
    ];
  };

  # Set your time zone.
  time.timeZone = "Europe/Rome";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "it_IT.UTF-8";
    LC_IDENTIFICATION = "it_IT.UTF-8";
    LC_MEASUREMENT = "it_IT.UTF-8";
    LC_MONETARY = "it_IT.UTF-8";
    LC_NAME = "it_IT.UTF-8";
    LC_NUMERIC = "it_IT.UTF-8";
    LC_PAPER = "it_IT.UTF-8";
    LC_TELEPHONE = "it_IT.UTF-8";
    LC_TIME = "it_IT.UTF-8";
  };

  # No desktop environment: the session is niri, with greetd + tuigreet as the
  # login screen, all in desktop.nix. GNOME was removed in migration phase 3;
  # the services and apps worth keeping from it are declared there.

  # The layout for everything that is not niri and not a TTY. No X server
  # runs here, so this looks like dead config and is not: nixpkgs builds
  # /etc/X11/xorg.conf.d/00-keyboard.conf out of it from
  # services.graphical-desktop, which greetd switches on, and localectl
  # reads that file to report the system layout. niri takes its own copy
  # (niri.kdl's xkb block, which says why it has to) and the TTYs take
  # console.keyMap below, so the layout is stated three times for three
  # readers. Keep them in step.
  services.xserver.xkb = {
    layout = "it";
    variant = "";
  };

  # Configure console keymap
  console.keyMap = "it2";

  # Enable CUPS to print documents.
  services.printing.enable = true;

  # Enable sound with pipewire.
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.users."edo" = {
    isNormalUser = true;
    description = "Edo";
    extraGroups = [
      "networkmanager"
      "wheel"
      # Read access to what the qBittorrent daemon downloads; see the
      # tmpfiles entry that creates that directory setgid to this group.
      "qbittorrent"
    ];
  };

  # Install firefox.
  programs.firefox = {
    enable = true;

    # Turn AV1 off, which sounds backwards and is not. YouTube picks a codec
    # from what the browser says it can play; Firefox decodes AV1 in software,
    # so it advertises it, so YouTube sends AV1 and this laptop decodes it on
    # four Zen+ threads. Meanwhile VP9 -- which the Vega 6 decodes in hardware
    # -- goes unused.
    #
    # Measured rather than assumed: vainfo on this machine lists
    # VAProfileVP9Profile0 and Profile2, H.264 and HEVC Main/Main10, and no
    # AV1 profile at all. That is the silicon, not a missing driver: AV1
    # decode on AMD starts with VCN 3, and this is a Raven with VCN 1. With
    # AV1 refused, YouTube falls back to VP9 and the decode leaves the CPU.
    #
    # Check it took from YouTube's own "Stats for nerds": the Codecs field
    # should read vp09, not av01. The trade is that a site serving AV1 with no
    # fallback will not play, which is what the status below is for.
    preferences = {
      "media.av1.enabled" = false;
    };

    # The module locks preferences by default, which would make this one
    # unchangeable from about:config. "user" sets it and leaves it adjustable,
    # so a site that needs AV1 can be dealt with in the moment rather than
    # with a rebuild.
    preferencesStatus = "user";
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # ----------------------------------------------------------- qBittorrent
  # The daemon rather than the desktop app: qbittorrent-nox, under its own
  # system user, started at boot, so a torrent keeps seeding with nobody
  # logged in and no window open. qbt-tui in the let block above is the
  # only interface to it.
  #
  # The GUI package came out when this went in, and the two really are
  # exclusive: each keeps its own session, so the same torrent list cannot
  # be in both, and they would collide on the Web UI port anyway -- the
  # second to start simply fails to bind.
  #
  # Everything the daemon knows is declared here, which is a stronger claim
  # than it looks. With serverConfig non-empty the module reinstalls
  # qBittorrent.conf from the store before every start, so a preference
  # changed through the API survives until the next restart and no longer.
  # Change settings here and rebuild; do not expect them to stick the other
  # way round. (Emptying serverConfig is the opposite trade: the daemon
  # then owns its own config and this file says nothing about it.)
  services.qbittorrent = {
    enable = true;

    # Fixed, rather than the random high port qBittorrent otherwise picks
    # and rewrites into its config: a stable number is what the firewall
    # hole below and the router's forward can both name. Nothing arrives
    # without that forward -- this laptop is behind NAT -- so the hole only
    # buys incoming peers once the router agrees too.
    torrentingPort = 6881;

    serverConfig = {
      # Without this nox will not start on a fresh profile at all: the
      # first run asks for the legal notice to be accepted on a terminal
      # that a systemd service does not have.
      LegalNotice.Accepted = true;

      Preferences.WebUI = {
        # Loopback only, and not negotiable given the next line: this API
        # adds torrents and rewrites the daemon's settings, so it must not
        # be reachable from the network. Not from the tailnet either --
        # --shields-up above already refuses that, but this does not rely
        # on it.
        Address = "127.0.0.1";

        # Authentication off for loopback clients, which is what keeps this
        # file free of secrets: the alternative is a Password_PBKDF2 hash,
        # and anything written from here is world-readable in the Nix
        # store. Safe only because of the Address line above.
        #
        # qbt-tui needs it: unless given an API key it always POSTs to
        # /api/v2/auth/login and then looks for a session cookie in the
        # reply. Measured on 5.2.2 rather than assumed -- with the bypass
        # on, that login returns 204 and still sets QBT_SID_<port>, which
        # is the cookie it checks for, so empty credentials get through.
        LocalHostAuth = false;
      };

      # Where downloads land. Not ~/Downloads, and that is not a
      # preference: the module's unit sets ProtectHome=yes, so /home does
      # not exist as far as this process is concerned. The directory is
      # created below, since the module makes only the profile and config
      # ones.
      #
      # This is the 5.x key. Preferences\Downloads\SavePath is the pre-4.2
      # spelling and is ignored; the name here is the one nox 5.2.2 writes
      # out itself.
      BitTorrent.Session.DefaultSavePath = "/var/lib/qBittorrent/downloads";
    };
  };

  # setgid, so everything written below inherits the qbittorrent group, and
  # group-writable, so a finished download can be read and moved out from a
  # normal login -- the files themselves come out 644 owned by the daemon's
  # user, and write permission on the directory is what allows deleting
  # them. edo is put in that group below.
  systemd.tmpfiles.settings.qbittorrent-downloads = {
    "/var/lib/qBittorrent/downloads"."d" = {
      mode = "2775";
      user = "qbittorrent";
      group = "qbittorrent";
    };
  };

  # The peer port, TCP for connections and UDP for DHT and uTP. Deliberately
  # not the module's openFirewall, which would open the Web UI port as well,
  # and that one is bound to loopback precisely so nothing can reach it.
  networking.firewall.allowedTCPPorts = [ 6881 ];
  networking.firewall.allowedUDPPorts = [ 6881 ];

  # List packages installed in system profile.
  # You can use https://search.nixos.org/ to find more packages (and options).
  environment.systemPackages = with pkgs; [
    claude-code
    cryptomator
    vlc
    telegram-desktop
    (python3.withPackages (ps: [
      ps.websockets
      ps.pyyaml
    ]))
    github-desktop
    localsend
    spotify
    mpv
    glow
    zed-editor # themed by terminal.nix, which builds its colourscheme
    btop
    apostrophe
    tor-browser
    yt-dlp
    qbtTui # the interface to the qbittorrent-nox service above
    anydesk
    google-chrome
  ];

  programs.nix-ld.enable = true;

  # Steam must come from this module, not environment.systemPackages: it is what
  # enables hardware.graphics.enable32Bit, without which the 32-bit client dies
  # at startup with "glXChooseVisual failed".
  programs.steam.enable = true;

  # This option defines the first version of NixOS you have installed on this particular machine,
  # and is used to maintain compatibility with application data (e.g. databases) created on older NixOS versions.
  #
  # Most users should NEVER change this value after the initial install, for any reason,
  # even if you've upgraded your system to a new NixOS release.
  #
  # This value does NOT affect the Nixpkgs version your packages and OS are pulled from,
  # so changing it will NOT upgrade your system - see https://nixos.org/manual/nixos/stable/#sec-upgrading for how
  # to actually do that.
  #
  # This value being lower than the current NixOS release does NOT mean your system is
  # out of date, out of support, or vulnerable.
  #
  # Do NOT change this value unless you have manually inspected all the changes it would make to your configuration,
  # and migrated your data accordingly.
  #
  # For more information, see `man configuration.nix` or https://nixos.org/manual/nixos/stable/options#opt-system.stateVersion .
  system.stateVersion = "26.05"; # Did you read the comment?

}
