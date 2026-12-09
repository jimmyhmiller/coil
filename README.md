# Coil

> **Experimental:** Coil is actively under development. We make no guarantees about stability. That said, it is a rather complete language. It is written in itself. If something is incomplete or missing, please feel free to file an issue and we will get it added.

Coil is a "lisp" that is as low level as C. The lisp here is in scare quotes to ensure that none of the die-hard lisp fans give me to much trouble. Coil is a lisp in much the same way Clojure is. But Coil's approach is quite different from Clojure. Coil aims to be a incredibly flexible langauge that can be molded infinitely to its end users needs. Because of this, it is out of the box a low level memory-unsafe imperative language. But it doesn't need to stay that way. Coil has incredibly power metaprogramming abilities that let you turn it into a language fit for purpose.

```clojure
(module example.shapes)
(import "coil.alloc" :as alloc)

(deftrait Shape [Self]
  (area [(shape Self)] (-> i64)))

(defsum Figure
  (Square [(side i64)])
  (Rectangle [(width i64) (height i64)])
  (Group [(left (ptr Figure)) (right (ptr Figure))]))

(impl Shape Figure
  (area [(figure Figure)] (-> i64)
    (match figure
      (Square [side] (* side side))
      (Rectangle [width height] (* width height))
      (Group [left right] (+ (area (load left)) (area (load right)))))))

;; unnecessary macro just to show them
(defn group-in [(arena Code) (left Code) (right Code)] (-> Code)
  `(Group (alloc/box! ~arena Figure ~left)
          (alloc/box! ~arena Figure ~right)))

(defn main [] (-> i64)
  (let [arena (alloc/arena-new 4096)
        scratch (alloc/arena-view arena)
        figure (group-in scratch (Square 4) (Rectangle 3 5))
        total (area figure)]
    (alloc/arena-release! arena)
    (println "Total area: {}" total)
    0))
```

While being as low level as c in terms of control of memory, Coil borrows many features from more modern languages like rust and takes some inspiration from zig as well. As you can see above, Coil has a trait system inspired by rust as well as proper sum types. It is a statically typed language as well. Macros are normal functions that take things of type `Code` and return `Code`.  Macros are one of the metaprogramming features of Coil, but not the most powerful ones. Like zig, coil has explicit allocators. Though, Coil's flexibility makes this truly a choice.

## Install
Prebuilt toolchains for macOS (Apple silicon, macOS 26.5 or newer) and Linux (x86-64, glibc 2.38 or newer, such as Ubuntu 24.04 or Debian 13) are on the [releases page](https://github.com/jimmyhmiller/coil/releases). Unpack one anywhere and put its `bin` on your `PATH`; the compiler finds its standard library beside itself. Linking a program needs a C toolchain (`cc`): the Xcode command line tools on macOS, gcc or clang on Linux.

```sh
mkdir -p ~/.coil
# macOS
curl -L https://github.com/jimmyhmiller/coil/releases/latest/download/coil-aarch64-apple-darwin.tar.gz | tar xz -C ~/.coil
# Linux
curl -L https://github.com/jimmyhmiller/coil/releases/latest/download/coil-x86_64-unknown-linux-gnu.tar.gz | tar xz -C ~/.coil
export PATH="$HOME/.coil/bin:$PATH"
coil --version
```

The binaries are not signed: download them with `curl` as above, not a browser, or macOS will quarantine them.

## Benchmarks
Benchmarks are all awful. There is no fair way to benchmark across languages. Do not take any of these results as indicative of general performance but only giving you an idea of what Coil is capable of. All graphs below are normalized with C (using clang) being 1. Lower than 1 means faster.

**Microbenchmarks.** Runtimes are relative to C (clang). The dashed line marks 1×. Lower is faster.

![Microbenchmarks PNG](docs/images/microbenchmarks.png)


These kinds of microbench marks are nice in some ways because they can be very similar in terms of implemenation details. But to get at a larger program, I chose implementations of lox.


![Lox benchmarks PNG](docs/images/lox-benchmarks.png)


## Metaprograms
Metaprograms are a concept taken from Jai, though I have never actually used Jai. I've only heard the description of them from Jonathan Blow and thought they would be an incredibly powerful mechanism for a langauge like this. Metaprograms are programs that run at compile that are handed full context of your entire program. Think of them like extensions to the compiler.

With metaprograms you can define your own reader getting rid of s-expressions altogether. You can define your own linting. You can define your own type system. You can make Coil a typesafe langauge. You can make coil hot reload. Metaprograms are incredibly powerful. (More on this in the future.)

## AI
I am pro-ai. Coil has been written by me using AI. I've used various models, iterated over time. I've also found that ai is remarkable good at Coil with one exception, which is AIs are still not great at lisp parenthesis all the time. That said, coil has a `coil balance` command that helps AIs fix their parens. Ais are also quite good at writing custom languages using metaprograms. (More on this in the future). If you are not for ai written software, Coil isn't for you.

## Backends
Coil compiles using llvm, but we do have our own backends as well for x86 and arm64. Right now the debug backend is the default. We are actually pretty darn close to parity with o3 for many things, but not enough yet to fully go all in on our optimizing backend yet. But, we are way faster compile time wise. For debug, we do default to our backend because it is both faster compile and runtime.

![Median CPU runtime in milliseconds for LLVM O0 and O3 and coil-backend debug and release](docs/images/coil-backend-runtime-ms.png)

![Median code generation time in milliseconds for LLVM O0 and O3 and coil-backend debug and release](docs/images/coil-backend-codegen-ms.png)

## Documentation
Documentation is still a major work in progress. There are llm written and meant to be llm consumed guides in the coil cli. But no hosted api docs and no tutorial yet. Those will come.
