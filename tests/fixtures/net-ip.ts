import net, { isIP, isIPv4, isIPv6 } from 'node:net'

function runCases() {
  const samples: unknown[] = [
    '0.0.0.0',
    '127.0.0.1',
    '255.255.255.255',
    '192.168.1.10',
    '01.2.3.4',
    '1.02.3.4',
    '256.0.0.1',
    '1.2.3',
    '1.2.3.4.5',
    '1.2.3.-1',
    ' 127.0.0.1',
    '127.0.0.1 ',
    '::',
    '::1',
    '2001:db8::1',
    '2001:0db8:85a3:0000:0000:8a2e:0370:7334',
    '::ffff:127.0.0.1',
    'fe80::1',
    '2001:db8:::1',
    '[::1]',
    'gggg::1',
    '',
    'localhost',
    123,
    null,
    undefined,
  ]
  for (const s of samples) {
    console.log(isIP(s as string), isIPv4(s as string), isIPv6(s as string), net.isIP(s as string))
  }
}

if (process.argv[2] === 'long') {
  const probe = ['127.0.0.1', '2001:db8::1', 'bad']
  let acc = 0
  for (let i = 0; i < 5000; i++) {
    acc += isIP(probe[0]) + isIP(probe[1]) + isIP(probe[2])
  }
  console.log('long', acc)
} else {
  runCases()
}
