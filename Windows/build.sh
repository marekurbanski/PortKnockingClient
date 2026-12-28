#!/bin/bash
# Builds Compiled/PortKnocker.exe (Windows, .NET Framework 4.6+).
#
#   macOS / Linux:  ./build.sh            (needs Mono: brew install mono)
#   Windows:        open PortKnockingClient.sln in Visual Studio and build "Release",
#                   or run: msbuild PortKnockingClient.sln -p:Configuration=Release
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(tr -d ' \t\r\n' < ../VERSION)
[[ $VERSION =~ ^[0-9]+\.[0-9]+$ ]] || { echo "Invalid VERSION: $VERSION" >&2; exit 1; }
sed -i.bak -E "s/Assembly(File)?Version\(\"[0-9.]+\"\)/Assembly\1Version(\"$VERSION.0.0\")/" \
  PortKnockingClient/Properties/AssemblyInfo.cs && rm -f PortKnockingClient/Properties/AssemblyInfo.cs.bak

CSC=$(command -v csc || true)
[[ -n $CSC ]] || { echo "Mono's csc not found. Install Mono (brew install mono) or build on Windows." >&2; exit 1; }
REFS=$(dirname "$(dirname "$(command -v mono)")")/lib/mono/4.6-api
[[ -d $REFS ]] || REFS=/Library/Frameworks/Mono.framework/Versions/Current/lib/mono/4.6-api

mkdir -p Compiled
cd PortKnockingClient
"$CSC" -nologo -target:winexe -optimize+ -langversion:7.3 -warn:4 \
  -nostdlib -noconfig -lib:"$REFS" \
  -r:mscorlib.dll -r:System.dll -r:System.Core.dll -r:System.Drawing.dll \
  -r:System.Windows.Forms.dll -r:System.Runtime.Serialization.dll -r:System.Xml.dll -r:Microsoft.VisualBasic.dll \
  -win32icon:PortKnocker.ico -win32manifest:Properties/app.manifest \
  -resource:PortKnocker.ico,PortKnocker.ico \
  -out:../Compiled/PortKnocker.exe \
  AboutForm.cs Connection.cs Knocker.cs MainForm.cs Program.cs StickyMenu.cs Updater.cs Properties/AssemblyInfo.cs
cp app.config ../Compiled/PortKnocker.exe.config
cd ..
echo "Built Compiled/PortKnocker.exe (version $VERSION)"
