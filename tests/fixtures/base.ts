export default class Base {
  static label = 'base'
  static describe() {
    return this.label
  }
  size = 1
  name: string
  constructor(name = 'Jex') {
    this.name = name
  }
  text() {
    return this.name + ':' + this.size
  }
  show() {
    return this.text()
  }
  getReader() {
    return () => this.text()
  }
}
