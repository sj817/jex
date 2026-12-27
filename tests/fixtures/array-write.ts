const values: any[] = []
const alias = values
console.log(alias.pop(), values.push(), values.push('a' + 1, 'b'), alias.length)
const nested = [values]
if (process.argv[2] === 'cycle') values.push(nested)
console.log(alias.pop(), values.pop(), values.length)
for(let i=0;i<1000;i++){
  alias.push({i})
  if(values.pop().i !== i) console.log('wrong')
}
console.log(values.length)
