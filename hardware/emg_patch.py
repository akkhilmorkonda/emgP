#!/usr/bin/env python3
"""EMG patch rev 1: netlist of record. Run: python3 emg_patch.py
Writes emg_patch.net (KiCad netlist), bom.csv, netlist_check.txt.
Pin numbers come from the manufacturers' pin tables (ADS1292 SBAS502C, MDBT42Q Ver. E, BMI270 rev 1.5,
TPS7A20 SBVS338, MCP73831). Footprint names are KiCad standard-library names and must be confirmed on import."""
import csv, uuid, collections, datetime
P = {}                              # ref -> dict(value, fp, pins)
N = collections.defaultdict(list)   # net -> [(ref, pin)]
NC = set()
def part(ref, value, fp, pins):
    P[ref] = dict(value=value, fp=fp, pins=set(str(p) for p in pins))
def net(name, *nodes):
    for n in nodes:
        r, p = n.split('.'); N[name].append((r, p))
def nc(*nodes):
    for n in nodes: NC.add(tuple(n.split('.')))
two = [1, 2]
def R(ref, val, a, b, fp='Resistor_SMD:R_0402_1005Metric'):
    part(ref, val, fp, two); net(a, ref + '.1'); net(b, ref + '.2')
def C(ref, val, a, b='GND', fp='Capacitor_SMD:C_0402_1005Metric'):
    part(ref, val, fp, two); net(a, ref + '.1'); net(b, ref + '.2')
C0603 = 'Capacitor_SMD:C_0603_1608Metric'
# ---------------- ICs and connectors ----------------
part('U1', 'ADS1292IPBS', 'Package_QFP:TQFP-32_5x5mm_P0.5mm', range(1, 33))
part('U2', 'MDBT42Q-512KV2', 'RF_Module:Raytac_MDBT42Q', range(1, 42))
part('U3', 'BMI270', 'Package_LGA:Bosch_LGA-14_3x2.5mm_P0.5mm', range(1, 15))
part('U4', 'TPS7A2030PDBVR', 'Package_TO_SOT_SMD:SOT-23-5', range(1, 6))      # digital 3.0 V
part('U5', 'TPS7A2030PDBVR', 'Package_TO_SOT_SMD:SOT-23-5', range(1, 6))      # analog 3.0 V
part('U6', 'MCP73831T-2ACI/OT', 'Package_TO_SOT_SMD:SOT-23-5', range(1, 6))   # 1 STAT 2 VSS 3 VBAT 4 VDD 5 PROG
part('J1', 'USB4125-GF-A', 'Connector_USB:USB_C_Receptacle_GCT_USB4125-xx-x_6P_TopMnt_Horizontal',
     ['A5', 'B5', 'A9', 'B9', 'A12', 'B12', 'S1'])
part('J2', 'JST-PH 2-pin for 120 mAh LiPo with protection', 'Connector_JST:JST_PH_S2B-PH-SM4-TB_1x02-1MP_P2.00mm_Horizontal', [1, 2, 'MP'])
part('J3', 'TC2030-NL', 'Connector:Tag-Connect_TC2030-IDC-NL_2x03_P1.27mm_Vertical', range(1, 7))
for r, v in [('J4', 'E_P snap wire pad'), ('J5', 'E_N snap wire pad'), ('J6', 'E_REF snap wire pad'),
             ('J7', 'IN2P pad'), ('J8', 'IN2N pad')]:
    part(r, v, 'TestPoint:TestPoint_Pad_2.0x2.0mm', [1])
part('SW1', 'PCM12SMTR', 'Button_Switch_SMD:SW_SPDT_PCM12', [1, 2, 3, 'SH'])
part('Y1', '32.768kHz 9pF 3215', 'Crystal:Crystal_SMD_3215-2Pin_3.2x1.5mm', two)
part('L1', '10uH 50mA', 'Inductor_SMD:L_0603_1608Metric', two)
part('L2', '15nH', 'Inductor_SMD:L_0402_1005Metric', two)
part('D1', 'LED green', 'LED_SMD:LED_0603_1608Metric', two)    # 1 = cathode, 2 = anode
part('D2', 'LED amber', 'LED_SMD:LED_0603_1608Metric', two)
# ---------------- power: USB-C -> charger -> cell -> switch -> two 3.0 V regulators ----------------
net('VBUS', 'J1.A9', 'J1.B9', 'U6.4'); net('GND', 'J1.A12', 'J1.B12', 'J1.S1')
R('R1', '5.1k', 'CC1', 'GND'); net('CC1', 'J1.A5'); R('R2', '5.1k', 'CC2', 'GND'); net('CC2', 'J1.B5')
C('C1', '4.7uF 10V', 'VBUS', fp=C0603)
net('VBAT', 'U6.3', 'J2.1', 'SW1.1'); net('GND', 'U6.2', 'J2.2', 'J2.MP', 'SW1.SH')
C('C2', '4.7uF 10V', 'VBAT', fp=C0603)
R('R3', '10k 1%', 'CHG_PROG', 'GND'); net('CHG_PROG', 'U6.5')            # 1000 V / 10 kohm = 100 mA
R('R4', '1k', 'VBUS', 'CHG_LED_A'); net('CHG_LED_A', 'D2.2'); net('CHG_STAT', 'D2.1', 'U6.1')
net('VSYS', 'SW1.2', 'U4.1', 'U4.3', 'U5.1', 'U5.3'); nc('SW1.3', 'U4.4', 'U5.4')   # EN tied to IN
C('C3', '1uF', 'VSYS'); C('C4', '1uF', 'VSYS')
net('GND', 'U4.2', 'U5.2'); net('3V0_D', 'U4.5'); net('3V0_A', 'U5.5')
C('C5', '1uF', '3V0_D'); C('C6', '1uF', '3V0_A'); C('C7', '10uF 6.3V', '3V0_D', fp=C0603)
R('R5', '1M 1%', 'VSYS', 'VBAT_SENSE'); R('R6', '1M 1%', 'VBAT_SENSE', 'GND'); C('C8', '100nF', 'VBAT_SENSE')
R('R7', '100k', 'VBUS', 'VBUS_DET'); R('R8', '100k', 'VBUS_DET', 'GND')
# ---------------- EMG front end: ADS1292 (U1) ----------------
R('R30', '0R', '3V0_A', 'AVDD'); R('R33', '0R', '3V0_D', 'DVDD')
net('AVDD', 'U1.12', 'U1.31', 'U1.32')          # unused IN3P/IN3N to AVDD per datasheet
net('DVDD', 'U1.23', 'U1.14')                   # CLKSEL high = internal oscillator
net('GND', 'U1.10', 'U1.13', 'U1.24')           # VREFN, AVSS, DGND
C('C10', '10uF 6.3V', 'AVDD', fp=C0603); C('C11', '100nF', 'AVDD')
C('C12', '10uF 6.3V', 'DVDD', fp=C0603); C('C13', '100nF', 'DVDD')
net('VREFP', 'U1.9'); C('C14', '10uF 6.3V', 'VREFP', fp=C0603); C('C15', '100nF', 'VREFP')
net('VCAP1', 'U1.11'); C('C16', '1uF', 'VCAP1'); net('VCAP2', 'U1.27'); C('C17', '1uF', 'VCAP2')
net('PGA1N', 'U1.1'); net('PGA1P', 'U1.2'); C('C18', '4.7nF C0G', 'PGA1P', 'PGA1N')
net('PGA2N', 'U1.7'); net('PGA2P', 'U1.8'); C('C19', '4.7nF C0G', 'PGA2P', 'PGA2N')
R('R10', '10k 1%', 'E_P', 'IN1P'); R('R11', '10k 1%', 'E_N', 'IN1N'); net('E_P', 'J4.1'); net('E_N', 'J5.1')
net('IN1P', 'U1.4'); net('IN1N', 'U1.3')
net('IN2P', 'U1.6', 'J7.1'); net('IN2N', 'U1.5', 'J8.1')
R('R31', '0R', 'IN2P', 'AVDD'); R('R32', '0R', 'IN2N', 'AVDD')            # channel 2 unused: inputs to AVDD
net('RLDOUT', 'U1.30'); net('RLDINV', 'U1.28')
R('R12', '1M 1%', 'RLDOUT', 'RLDINV'); C('C20', '1.5nF C0G', 'RLDOUT', 'RLDINV')
R('R13', '100k 1%', 'RLDOUT', 'E_REF'); net('E_REF', 'J6.1')             # limits reference-electrode current
R('R14', '0R', 'E_REF', 'RLDIN'); net('RLDIN', 'U1.29')                  # to confirm against datasheet RLD figure
net('ADS_GPIO1', 'U1.26'); R('R15', '10k', 'ADS_GPIO1', 'GND'); net('ADS_GPIO2', 'U1.25'); R('R16', '10k', 'ADS_GPIO2', 'GND')
part('TP1', 'ADS CLK', 'TestPoint:TestPoint_Pad_D1.0mm', [1]); net('ADS_CLK', 'U1.17', 'TP1.1')
net('ADS_CS', 'U1.18', 'U2.25'); net('ADS_MISO', 'U1.21', 'U2.26'); net('ADS_MOSI', 'U1.19', 'U2.27')
net('ADS_SCLK', 'U1.20', 'U2.28'); net('ADS_DRDY', 'U1.22', 'U2.29')
net('ADS_RESET', 'U1.15', 'U2.30'); net('ADS_START', 'U1.16', 'U2.31')
R('R17', '100k', 'ADS_RESET', 'GND'); R('R18', '100k', 'ADS_START', 'GND')   # held low until firmware runs
# ---------------- Bluetooth module: MDBT42Q (U2) ----------------
net('3V0_D', 'U2.11'); net('GND', 'U2.1', 'U2.12', 'U2.24', 'U2.39')
C('C21', '100nF', '3V0_D'); C('C22', '4.7uF 10V', '3V0_D', fp=C0603)
net('DCC', 'U2.10', 'L1.1'); net('DCC_MID', 'L1.2', 'L2.1'); net('DEC4', 'L2.2', 'U2.9'); C('C23', '1uF', 'DEC4')
net('XL1', 'U2.13', 'Y1.1'); net('XL2', 'U2.14', 'Y1.2'); C('C24', '12pF C0G', 'XL1'); C('C25', '12pF C0G', 'XL2')
net('VBAT_SENSE', 'U2.15'); net('VBUS_DET', 'U2.33')                     # P0.02 analog, P0.19
net('LED', 'U2.34'); R('R20', '1k', 'LED', 'LED_A'); net('LED_A', 'D1.2'); net('GND', 'D1.1')   # P0.20
net('SWO', 'U2.32', 'J3.6'); net('NRESET', 'U2.35', 'J3.3'); net('SWDCLK', 'U2.36', 'J3.4'); net('SWDIO', 'U2.37', 'J3.2')
net('3V0_D', 'J3.1'); net('GND', 'J3.5')
nc(*['U2.%d' % p for p in (2, 3, 4, 5, 6, 7, 8, 22, 23, 38, 40, 41)])    # radio-side GPIO and NFC pins unused
# ---------------- IMU: BMI270 (U3), 4-wire SPI ----------------
net('IMU_MISO', 'U3.1', 'U2.21'); net('IMU_MOSI', 'U3.14', 'U2.20'); net('IMU_SCK', 'U3.13', 'U2.19'); net('IMU_CS', 'U3.12', 'U2.18')
net('IMU_INT1', 'U3.4', 'U2.17'); net('IMU_INT2', 'U3.9', 'U2.16')
net('3V0_D', 'U3.5', 'U3.8', 'U3.2', 'U3.3'); net('GND', 'U3.6', 'U3.7'); nc('U3.10', 'U3.11')   # ASDx/ASCx to VDDIO
C('C26', '100nF', '3V0_D'); C('C27', '100nF', '3V0_D')
for i, n in enumerate(['VSYS', '3V0_D', '3V0_A', 'VREFP', 'ADS_DRDY', 'ADS_SCLK', 'ADS_MISO', 'ADS_MOSI', 'GND', 'IMU_INT1'], start=2):
    part('TP%d' % i, n, 'TestPoint:TestPoint_Pad_D1.0mm', [1]); net(n, 'TP%d.1' % i)
# ---------------- checks ----------------
errs = []; used = collections.Counter()
for name, nodes in N.items():
    for r, p in nodes:
        if r not in P: errs.append('net %s: unknown part %s' % (name, r))
        elif p not in P[r]['pins']: errs.append('net %s: %s has no pin %s' % (name, r, p))
        used[(r, p)] += 1
for k, c in used.items():
    if c > 1: errs.append('pin %s.%s is on more than one net' % k)
for r, d in P.items():
    for p in d['pins']:
        if (r, p) not in used and (r, p) not in NC: errs.append('unconnected pin %s.%s' % (r, p))
for k in NC:
    if k in used: errs.append('pin %s.%s is marked NC but connected' % k)
for n, nodes in N.items():
    if len(nodes) < 2: errs.append('net %s has only one node' % n)
sources = {'VBUS': 'J1', 'VBAT': 'J2', 'VSYS': 'SW1', '3V0_D': 'U4', '3V0_A': 'U5', 'AVDD': 'R30', 'DVDD': 'R33'}
for n, d in sources.items():
    if not any(r == d for r, _ in N[n]): errs.append('power net %s lacks its source %s' % (n, d))
rep = ['EMG patch rev 1 netlist check, %s' % datetime.date.today(),
       'parts: %d   nets: %d   pin connections: %d   pins marked not-connected: %d'
       % (len(P), len(N), sum(len(v) for v in N.values()), len(NC)),
       'errors: %d' % len(errs)] + errs
open('netlist_check.txt', 'w').write('\n'.join(rep) + '\n'); print('\n'.join(rep))
# ---------------- outputs ----------------
q = lambda s: '"%s"' % str(s).replace('"', "'")
o = ['(export (version "E")', ' (design (source "emg_patch.py") (tool "emg_patch.py"))', ' (components']
for r in sorted(P):
    o.append('  (comp (ref %s) (value %s) (footprint %s) (tstamps %s))'
             % (q(r), q(P[r]['value']), q(P[r]['fp']), q(uuid.uuid5(uuid.NAMESPACE_DNS, 'emg.' + r))))
o.append(' )'); o.append(' (nets')
for i, n in enumerate(sorted(N), 1):
    o.append('  (net (code %s) (name %s)' % (q(i), q(n)))
    for r, p in N[n]: o.append('   (node (ref %s) (pin %s))' % (q(r), q(p)))
    o.append('  )')
o.append(' ))'); open('emg_patch.net', 'w').write('\n'.join(o) + '\n')
g = collections.defaultdict(list)
for r, d in P.items(): g[(d['value'], d['fp'])].append(r)
key = lambda s: (s.rstrip('0123456789'), int(''.join(c for c in s if c.isdigit()) or 0))
with open('bom.csv', 'w', newline='') as f:
    w = csv.writer(f); w.writerow(['Qty', 'Value', 'Footprint', 'References'])
    for (v, fp), refs in sorted(g.items(), key=lambda x: key(sorted(x[1], key=key)[0])):
        w.writerow([len(refs), v, fp, ' '.join(sorted(refs, key=key))])
print('BOM lines: %d   total parts: %d' % (len(g), len(P)))
