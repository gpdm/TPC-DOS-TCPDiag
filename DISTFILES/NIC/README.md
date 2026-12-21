# DOS Packet Drivers

As only mTCP and Trumpet's TCP for DOS are supported,
this strictly requires NIC drivers for the Packer Driver specification.

You'll find some collections on

* [georgpotthast.de](http://www.georgpotthast.de/sioux/packet.htm)
* [packetdriversdos.net (via archive.org)](https://web.archive.org/web/20240204203534/http://packetdriversdos.net/)
* [crynwr.com](http://crynwr.com/drivers/)
* [ISA 8-bit Ethernet Controller NE2000 Clone](https://github.com/skiselev/isa8_eth/blob/main/software/driver)
* [3C509B-nestor - 8088-compatible Driver for 3C509(B) NICs](https://github.com/hackerb9/3C509B-nestor)
* [3CCFGCLI - 8088-compatible config tool for 3C509(B) NICs](https://github.com/gpdm/TPC-3CCFGCLI)

Unless stated otherwise, all packet drivers have been sourced from the locations above.

For now, as no auto-probing is implemented, the directory structures looks like this:

```
\NICS
\NICS\NE2000
\NICS\NE2000\NE2000.COM
```

Be careful when using the [AUTOLOAD](../README.md#auto-loading-of-nic-packet-drivers),
and adapt your pathnames to match the actual directory structure.


# Alternate Sources

Besides the more general collections above, some additional packet drivers
were sourced from:

* [SMC8013 from ardent-tool.com](https://ardent-tool.com/NIC/SMC_8013.html)
 * this driver also supports the older WD8003, but is a later implementation based on the CRYNWR framework

