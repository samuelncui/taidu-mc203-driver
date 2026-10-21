# Optional Mac Mouse Fix 2.2.5 discovery patch

This reference patch adds a mouse match for Karabiner's vendor `0x16c0` and
product `0x27da` without requiring a Transport property. The installed virtual
mouse has no Transport property, so upstream's USB/Bluetooth-only matching
does not discover it. The match covers Karabiner pointing devices generally;
it does not authenticate a TAIDU device.

Target upstream revision:
`c4340078240f19e3ad457de8289179c5a7c096ed` (2.2.5).
Original `Helper/Devices/DeviceManager.m` SHA-256:
`8cf8810c7a803099d2dd72c0adeec5d927e69cdfe0d8df918fce75f19c3a27db`.

From a checkout of that revision, apply `2.2.5-karabiner-pointing.patch` using
`git apply --check` and then `git apply`; `git apply --reverse` restores it.
Application and reversal were checked against the exact original source.
The modified application has not been built, installed or functionally tested.
Building the upstream application requires full Xcode; signing and Accessibility
approval must also be checked before deployment.

This is an alternative to the proposed built-in input enhancement module, not
part of the installed adapter or its installer. Do not enable both transformations
on the same mouse stream. The upstream source is MIT licensed; its original
notice is retained in [LICENSE](LICENSE).
