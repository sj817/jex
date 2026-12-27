const name = process.argv[2]
const hello = "你好，" + (name === undefined ? "Jex" : name)
console.log(hello, 6 * 7, true)
