@ECHO OFF

SET MTCPCFG=A:\MTCP.CFG
IF NOT "%RAMDRV%"=="" SET MTCPCFG=%RAMDRV%\MTCP.CFG

IF NOT "%RAMDRV%"=="" %RAMDRV%
IF "%RAMDRV%/"=="/" A:
CD \

REM static definitions, don't override
SET IP=undef
SET NETMASK=undef
SET PACKETINT=0x60
SET MUX_PKTINT=60
SET MTCP_PKTINT=62
SET TTCP_PKTINT=61

REM runtime definable override via A:\RUNTIME\SETNIC.BAT
SET NETIRQ=5
SET NETIOADDR=0x300

REM Call SETNIC.BAT to redefine NIC hw parameters
:SETNIC
        CALL SETNIC.BAT


REM Select and load NIC driver
:LOADNIC
        CALL LOADNIC.BAT
        IF ERRORLEVEL 1 GOTO SKIPLOAD

REM Switch to next disk, if needed
:SWD_NET
        IF EXIST A:\NET\PKTMUX.EXE GOTO INITPMUX
        CLS
        ECHO Insert next disk.
        ECHO.
        ECHO For 1.44M, 1.2M and 720K disk sets:
        ECHO     DOS TCP/IP Diagnostics, Disk 1
        ECHO.
        ECHO For 360K disk sets:
        ECHO     DOS TCP/IP Diagnostics, Disk 2
        ECHO.
        CHOICE /C:C /N "Press 'C' to continue ... "
GOTO SWD_NET


:INITPMUX
        A:\NET\PKTMUX 2 | FIND "No Packet Driver found"
        IF ERRORLEVEL 1 GOTO INITNET

        REM No packet driver found. Return to driver selection.
GOTO LOADNIC


:INITNET
        ECHO Loading Packet Driver multiplexer for MTCP ...
        A:\NET\PKTDRV %MUX_PKTINT% %MTCP_PKTINT%

        A:\NET\PKTTOOL SCAN | FIND "No packet drivers found"
        IF ERRORLEVEL 1 GOTO STARTNET
        
        REM No packet driver found. Return to driver selection.
GOTO LOADNIC


:STARTNET
        ECHO Creating %MTCPCFG% config ...
        QECHO "PACKETINT %MTCP_PKTINT%" CR LF >%MTCPCFG%
        QECHO "MTU 1500" CR LF >>%MTCPCFG%
        
        CHOICE /C:YN "Use DHCP client? "
        IF ERRORLEVEL 2 GOTO APIPA

        ECHO Loading DHCP client ...
        A:\NET\DHCP -retries 2 -timeout 20
        IF ERRORLEVEL 1 GOTO DHCPFAIL

        REM If DHCP succeeded, push IP & Netmask to environment
        CALL IPADDR.BAT
        CALL NETMASK.BAT
GOTO ICMPRESPONDER


:DHCPFAIL
        ECHO DHCP Error: No IP address could be leased!
        ECHO Will proceed with APIPA IP configuration now.
        ECHO.

:APIPA
        ECHO Use automatic link-local ("APIPA") addressing
        ECHO from 169.254.0.0/16 range instead of DHCP.
        ECHO No collision checking will be done when trying to assign IP.
        ECHO.
        REM As per RFC 3927, first and last /24 from the 169.254.0.0/16 range should not be assigned
        REM As per my own long-lasting network engineering experience, avoid also the .0 and .255
        REM addresses within the aggregate prefix, just because they are commonly problematic,
        REM especially with old software implementations.
        RANDOM 1,254 | NSET IP=169.254.$1
        RANDOM 1,254 | NSET IP=%IP%.$1
        SET NETMASK=255.255.0.0

        CHOICE /C:. /T:.,2 /N "Auto-assigned address: %IP%/%NETMASK%"

        ECHO Saving IP config ...
        QECHO "IPADDR %IP%" CR LF >>%MTCPCFG% 
        QECHO "NETMASK %NETMASK%" CR LF >>%MTCPCFG% 


:ICMPRESPONDER
        CHKMEM 512
        IF ERRORLEVEL 1 GOTO NOICMPRESPONDER

        ECHO Loading Packet Driver multiplexer for TTCP ...
        A:\NET\PKTDRV %MUX_PKTINT% %TTCP_PKTINT%
        
        ECHO Running Trumpet TCP as permanent ICMP responder ...
        A:\NET\TCPDRV

        CHOICE /C:. /T:.,2 /N ""
        GOTO SETPROMPT


:NOICMPRESPONDER
        ECHO Warning: Not enough conventional memory to load
        ECHO Packet Driver multiplexer and ICMP responder.
        ECHO.
        ECHO Continuing without it. System won't respond to pings,
        ECHO but egress connectivity will work fine.

        CHOICE /C:. /T:.,2 /N ""


:SETPROMPT
        SET PROMPT=[%IP%] $p$g

:NETMENU
        CALL NETMENU.BAT
GOTO END

:SKIPLOAD
ECHO Neither NIC drivers nor TCP/IP stack were loaded.
ECHO Just type 'NETINIT' to come back.
ECHO Type 'HELP' for assistance.
ECHO Good bye.

:END
