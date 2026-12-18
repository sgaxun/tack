export type Locale = 'zh' | 'en';

export interface TextSegment {
  text: string;
  strong?: boolean;
}

export interface FeatureRowCopy {
  slot: string;
  kicker: string;
  title: string;
  body: TextSegment[];
  fit?: 'cover' | 'stage' | 'split-portrait';
  animatedHint?: boolean;
  tone: 'blue' | 'indigo' | 'teal' | 'violet';
}

export interface SiteCopy {
  lang: Locale;
  meta: {
    title: string;
    description: string;
  };
  nav: {
    features: string;
    more: string;
    install: string;
    faq: string;
    download: string;
    altLangLabel: string;
  };
  hero: {
    eyebrow: string;
    title: string;
    lede: TextSegment[];
    primaryCta: string;
    ghostCta: string;
    metaSuffix: string;
    beforeLabel: string;
    afterLabel: string;
    replayLabel: string;
  };
  featuresHeader: {
    title: string;
    sub: TextSegment[];
  };
  featureRows: FeatureRowCopy[];
  gallery: {
    title: string;
    sub: string;
    items: Array<{
      slot: string;
      caption: string;
      animatedHint?: boolean;
      tone: 'blue' | 'indigo' | 'teal' | 'violet';
    }>;
  };
  allFeatures: {
    title: string;
    sub: string;
    groups: Array<{
      title: string;
      items: string[];
    }>;
  };
  more: {
    title: string;
    sub: TextSegment[];
    tiles: Array<{
      icon: string;
      title: string;
      desc: string;
    }>;
    chips: string[];
    note: string;
  };
  install: {
    title: string;
    sub: string;
    steps: Array<{
      num: string;
      title: string;
      desc: string;
    }>;
    sourceLabel: string;
    sourceCmd: string;
    copyBtn: string;
    copiedBtn: string;
  };
  faq: {
    title: string;
    items: Array<{
      q: string;
      a: string;
    }>;
  };
  footer: {
    left: string;
    links: {
      github: string;
      releases: string;
      roadmap: string;
      readme: string;
    };
  };
}
