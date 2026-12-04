# Dual License and BOA Branches Explained

**BOA** remains a **Free/Libre Open Source Project**. While all of **BOA** code is **Free/Libre Open Source**, only the **BOA LTS** branch and **Ægir** are available without any cost or restrictions.

All of BOA's code is licensed under the GNU GPL, version 2 or later; see LICENSE.

- **LTS**: This public branch remains completely free to use without any commercial license, as it has been from the beginning (previously named HEAD or STABLE). This branch should be considered the **BOA Long Term Support** variant.

- **DEV**: This public branch requires a commercial license for both installation and upgrades. It includes the latest features, security updates, bug fixes, and updated service versions. This branch should not be used in production without extensive testing. One exception exists for testing: a system whose hostname ends in `.sslip.io` (a public wildcard DNS service that resolves any such name to the IP address embedded in it, so a throwaway test box needs no DNS setup) may install and upgrade the **DEV** branch without a license. This is how **BOA** itself tests every change end to end on **DEV** before it reaches **LTS** or **PRO**; it is not a production setup and does not extend to the **PRO** branch.

- **PRO**: This public branch requires a commercial license and is available only as an upgrade from either LTS or DEV (or previous HEAD/STABLE). It offers new releases once ready, closely following the tested DEV branch.

- **OMM**: This private branch is managed separately, with some unused components removed and others added. It is generally simplified for easier maintenance and adheres to modern coding standards.

You can install only **BOA LTS** and then upgrade to **PRO** with a license from [Omega8.cc](https://omega8.cc/licenses).

## **LTS** branch: kept current alongside **PRO**

The LTS branch is **kept up to date alongside PRO**: frequent security updates and serious new-feature work are ongoing — and the free branch receives them.

The **extended backup sub-system** is available **exclusively for BOA PRO**, as outlined in the [ROADMAP](https://github.com/omega8cc/boa/tree/5.x-dev/ROADMAP.md).

For a professionally supported stack — the PRO support levels, monitoring and managed updates behind your own servers — [BOA PRO](https://omega8.cc/licenses) is the recommended upgrade path.

## Practical Differences Between **LTS** and **PRO**

**LTS** is kept **1:1** with **PRO**: both branches receive the same improvements, bug fixes, and new features. The only functional difference is the **extended backup sub-system**, available exclusively in **BOA PRO**.

The **PRO** is available in three variants, and while all **BOA PRO** licenses grant access to the same **BOA PRO** branch and features, they differ in terms of available support levels. The names are new; the tiers are not: **PRO Self** was Basic Support, **PRO Assisted** was Advanced Support, and **PRO Hands-Off** was Hands-Off Experience.

### **PRO Self**

This license is designed for **BOA** users familiar with managing and monitoring their own systems who don't need extended support, monitoring, or assistance in managing their **BOA** installation and updates. Our support is limited to the Issue Queue on GitHub without any kind of SLA or Best Effort guarantee.

Ideal for: Small businesses or developers who need basic support and can handle issues independently or with community help.

### **PRO Assisted**

This license is designed for **BOA** users who are familiar with managing their own server but need assistance in handling their custom needs or fixing individual problems privately via our helpdesk at [Ægir Helpdesk](https://aegir.happyfox.com), without posting details on GitHub. There is no SLA guarantee, only a Best Effort guarantee. System local and remote uptime monitoring with Site24x7 is included.

Ideal for: Medium to large businesses needing reliable support during business hours with quick response times for critical issues.

### **PRO Hands-Off**

This license is for **BOA** users who prefer to delegate all the work needed to maintain their **BOA** server, including regular upgrades (both **BOA** and major OS upgrades), active monitoring, and responding to DoS incidents. It comes with a fully managed **BOA PRO** installation you can use without worrying about anything else, with our general SLA guarantee applied: [Omega8.cc SLA](https://omega8.cc/sla). System local and remote uptime monitoring with Site24x7 is included.

Ideal for: Enterprises requiring comprehensive, around-the-clock support with quick response times for all issues.

You can obtain a **BOA PRO** license from [Omega8.cc](https://omega8.cc/licenses).

## **PRO-Only** Features

The **extended backup sub-system** is exclusive to **BOA PRO** — designed as something extra for those who decided to support BOA.

Check out the details in [ROADMAP](https://github.com/omega8cc/boa/tree/5.x-dev/ROADMAP.md)
