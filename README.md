# TPC-DOS-TCPDiag

Minimalist DOS TCP/IP Boot Floppies, just enough to get an old IBM compatible PC
onto an IP network, and conduct some basic diagnostics.

This was featured on my [video on YT](https://www.youtube.com/watch?v=18A993m9Pm8).

The reason to build this was simple: I wanted a set of boot disks that I could use
on 80s/90s retro PCs, to help in setting up and conducting base diagnostics on
vintage networks, like 10Base2 Ethernet using the TCP/IP protocol.

It's not meant for day-to-day use, as many things are intentionally left out.
It's meant for diagnostics, not much more.


## TLDR; Gimme the Disks!

Check the [releases page](https://github.com/gpdm/TPC-DOS-TCPDiag/releases) for the most recent disk images.
The following disk formats are provided:

* 1.44M
* 1.2M
* 720K
* 360K

No disk images are available for 320K, 180K or 160K formats.

The disks include:

* FreeDOS
* DOS Packet Drivers for NE2000/2100, 3C503, 3C509, 3C905, Kingston KNE2021LC, AMD PCNet, RTL8019, RTL8029, RTL8139, InterLAN NI5010, [ISA8_ETH Reproduction (NE2000-clone)](https://github.com/skiselev/isa8_eth), Xircom XPT, and others
* Basic mTCP diag tools
* Trumpet TCP For DOS (just `TCPDRV`)
* PKTMUX, Packet Driver Multiplexer
* some utilities for the included batch files
* runtime configuration (read more below)

Depending on the floppy format, the drivers are split across multiple disks.
Boot from disk 1 and select your NIC. You'll be told which disk to insert.


## How to Build yourself

Originally I created this on IBM PC DOS 6.1.
The build has since been ported to a Unix shell script, and the disks now
boot FreeDOS, with the IBM PC and XT still in mind.

You can build the images on Linux or macOS.
Make sure you have Bash, mtools, curl, unzip and shasum installed.

Clone this repository and run:

```sh
./build.sh
```

The script downloads the required upstream archives, as defined in
[sources.conf](sources.conf), and verifies their checksums.
The NIC drivers are included in `DISTFILES/NIC`.

All four disk formats are built in one go. You'll find the images
and their manifests in `BUILD/images`.


## Runtime Configuration

I created this disk set with some minimalistic "usability" in mind.
It can run fully interactive, but also has some preconfiguration possibilities available.

Network initialization is started at boot. You can cancel it and return to
the DOS prompt. Type `NETINIT` to start it again, or `HELP`.


### Preset for NIC Hardware Configuration

`NETINIT.BAT` works with variables, so things are easier to adapt.

The default settings for the network card are hardcoded as follows in [NETINIT.BAT](DISTFILES/RUNTIME/NETINIT.BAT):

```
SET NETIRQ=5
SET NETIOADDR=0x300
```

But to facilitate a more dynamic approach for runtime configuring these parameters,
you can set overrides in [SETNIC.BAT](DISTFILES/RUNTIME/SETNIC.BAT), i.e. like so:

```
@ECHO OFF
SET NETIRQ=10
SET NETIOADDR=0x300
```

`NETINIT.BAT` will load `SETNIC.BAT` and use the parameters as defined in there.


### Loading of NIC Packet Drivers

There's no such thing as hardware auto-detection, so it all depends on loading the drivers yourself.

`LOADNIC.BAT` lets you select a NIC. If there's an `AUTOLOAD.BAT` in the
selected NIC directory, you can run it, or drop to the shell to load the
driver yourself.

A typical command line, using the environment variables defined above, may look like this:

```
\NIC\NE2000\NE2000 %PACKETINT% %NETIRQ% %NETIOADDR%
```

Type `exit` to resume network initialization after loading the driver manually.

Once the network is up, `NETMENU` brings up the diagnostics menu.


## To Do

Some things missing for now, that I might include eventually:

* PPP dialling support (LSPPP and EPPPD)
* maybe include `NC` (netcat)
* Add IPX/SPX support (minimalistic)

## Known Issues

* APIPA intentionally excludes .0 and .255 host IPs, to avoid issues with some old TCP/IP implementations.
* APIPA doesn't do collision checking. IP collision could occur. With over 64k assignable IPs, not very likely, but it could happen. Watch out for ARP collisions.

## FAQ

### Why is driver for <random> NIC not included?

I built this mainly for myself, so naturally it only includes drivers for NICs I own myself.
But I'm happy to add more drivers if there's a need for it.

### Can this be enhanced for IPX/SPX?

Totally, yes. I'll do that one day.

### Why is <random> tool not included?

Most likely because I didn't bother. First and foremost, this is not a general purpose network server thing,
it started this mainly as a diagnostic and setup aid, especially for dealing with old NICs of unknown working state.

As such, it just provides enough to get going, make a connection and some simple tests.

But if a tool is small and adds good value, I'm happy to add it.

## Sources and licensing

The original TPC-DOS-TCPDiag scripts, configuration files and documentation are licensed under the [MIT License](LICENSE).

All third party components retain their respective licenses. The upstream packages, versions, checksums and source URLs are listed in [sources.conf](sources.conf).

See [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) for further details.