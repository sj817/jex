function shadow(Math: any, Array: any) {
  console.log(Math.PI, Array.length)
}
shadow({ PI: 3 }, [1,2])
const input = process.argv[2] === undefined ? "  我😊爱 Jex  " : process.argv[2]
const s = input.trim()
console.log(s.length, s[0], s.at(-1), s.charCodeAt(1), s.charCodeAt(2), s.charCodeAt(99))
console.log(s.slice(1,3), s.substring(3,1), s.slice(-3), s[90])
console.log(s.charAt(0), s.charAt(-1), s.at(-99), s.startsWith('😊',1), s.endsWith('爱',4))
console.log(s.indexOf('爱'), s.indexOf('',100), s.includes('Jex',-3), 'ab'.toUpperCase().toLowerCase())
console.log('a:b::c:'.split(':').join('|'), 'a中'.split('').length, ''.split('').length, 'abc'.split().join())
console.log('a-b-c'.split('-',2).join(':'), 'ab'.split('',0).length, 'ab'.split('',-1).join(''))
const nums = [1,NaN,3,undefined,null,-0]
console.log(Array.isArray(nums), Array.isArray({}), nums.includes(NaN), nums.indexOf(NaN), nums.includes(1,-1))
console.log(nums.indexOf(3,-5),nums.at(-2),nums.at(99),nums.slice(1,-1).join(), nums.join(':'))
const item={name:'one'}
const copy=[item].slice()
console.log(copy.at(0)===item,copy.includes(item),copy.indexOf(item))
console.log(Math.min(),Math.max(),Math.abs(-8),Math.floor(-1.2),Math.ceil(-0.2),Math.trunc(-1.6))
console.log(Math.round(-1.5), Math.round(-0.5),Math.round(0.49999999999999994),Math.sign(-0))
console.log(Math.max(-0,0), Math.min(0,-0), Math.min(1,NaN), Math.sign(NaN),Math.sqrt(-2),Math.abs())
console.log(Math.pow(2,3),Math.pow(1,Infinity),Math.sin(0),Math.cos(0),Math.exp(0),Math.log(1),Math.log2(8),Math.log10(100))
console.log(Math.round(Math.PI*100), Math.floor(Math.E), Math.sqrt(16))
let last=''
for(let i=0;i<1000;i++){
  last=(' a,b,'+i).trim().split(',').slice(1).join('-')
}
console.log(last)
