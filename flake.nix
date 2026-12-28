{
  description = "Development environment for the bare_metal FPGA workshop (iCE40UP5K)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    bare-metal-bootloader = {
      url = "git+https://codeberg.org/wenzellabs/bare_metal_bootloader?ref=master";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      bare-metal-bootloader,
    }:
    let
      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems =
        f: nixpkgs.lib.genAttrs supportedSystems (system: f nixpkgs.legacyPackages.${system});

      mkTinyprog =
        pkgs:
        pkgs.python3Packages.buildPythonApplication {
          pname = "tinyprog";
          version = "1.0.24.dev0+g${bare-metal-bootloader.shortRev or "dirty"}";
          pyproject = true;

          src = "${bare-metal-bootloader}/programmer";

          # On macOS, tinyprog skips pyserial (AppleUSBCDC hangs) and uses pyusb/libusb,
          # but filters out devices where AppleUSBCDC is attached to interface 1.
          # libusb can still talk to the bootloader directly on Darwin.
          postPatch = ''
            substituteInPlace tinyprog/__init__.py \
              --replace-fail 'if not d.is_kernel_driver_active(1)' \
                             'if platform.system() == "Darwin" or not d.is_kernel_driver_active(1)'
          '';

          build-system = with pkgs.python3Packages; [
            setuptools
            setuptools-scm
          ];

          dependencies = with pkgs.python3Packages; [
            pyserial
            jsonmerge
            intelhex
            tqdm
            six
            packaging
            pyusb
          ];

          pythonImportsCheck = [ "tinyprog" ];

          meta = {
            description = "Programmer for FPGA boards using the bare_metal / TinyFPGA USB Bootloader";
            homepage = "https://codeberg.org/wenzellabs/bare_metal_bootloader/src/branch/master/programmer";
            license = pkgs.lib.licenses.gpl3Plus;
            mainProgram = "tinyprog";
          };
        };
    in
    {
      packages = forAllSystems (pkgs: {
        tinyprog = mkTinyprog pkgs;
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.yosys
            pkgs.icestorm
            (if pkgs.stdenv.hostPlatform.isDarwin then pkgs.nextpnr else pkgs.nextpnrWithGui)
            self.packages.${pkgs.stdenv.hostPlatform.system}.tinyprog
            pkgs.iverilog
            pkgs.verilator
            pkgs.surfer
            pkgs.gtkwave
            pkgs.gnumake
            pkgs.git
          ];
        };
      });
    };
}
