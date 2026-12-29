import { describeEven, evenCalls, isEven } from './even.ts'
import { describeOdd, isOdd, oddCalls } from './odd.ts'

console.log(
  isEven(6),
  isOdd(5),
  isEven(3),
  describeEven(4),
  describeOdd(3),
  evenCalls,
  oddCalls,
)
