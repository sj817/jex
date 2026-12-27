const raw = process.argv[2] === undefined ? '  tea,coffee,juice  ' : process.argv[2]
const drinks = raw.trim().split(',')
console.log(drinks.length, drinks.at(-1), drinks.slice(0, 2).join(' / '))
console.log('coffee?', drinks.includes('coffee'))
const area = Math.PI * Math.pow(3, 2)
console.log('area', Math.round(area * 100) / 100)
console.log('abc'.toUpperCase(), 'JEX'.toLowerCase(), '中文'.length)
