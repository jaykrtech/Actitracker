import React, { useEffect, useState } from 'react';
import { motion as Motion } from 'framer-motion';

export default function RadialGauge({ currentPoints, targetPoints, label }) {
  const percentage = targetPoints > 0 ? Math.min((currentPoints / targetPoints) * 100, 100) : 0;
  
  // SVG Ring Dimensions
  const radius = 50; 
  const circumference = 2 * Math.PI * radius;
  const strokeOffset = circumference - (percentage / 100) * circumference;

  // React state for animated numbers
  const [displayedPercentage, setDisplayedPercentage] = useState(0);
  const [displayedPoints, setDisplayedPoints] = useState(0);

  // Smooth value-increment counter effect
  useEffect(() => {
    let pctStart = displayedPercentage;
    let ptsStart = displayedPoints;
    const duration = 1200; // Matches circle animation duration (1.2s)
    const frameRate = 1000 / 60; // 60 FPS
    const totalFrames = Math.round(duration / frameRate);
    let frame = 0;

    const counterInterval = setInterval(() => {
      frame++;
      const progress = frame / totalFrames;
      
      // Ease-out calculation for smooth deceleration
      const easeOutProgress = 1 - Math.pow(1 - progress, 3);

      setDisplayedPercentage(Math.round(pctStart + (percentage - pctStart) * easeOutProgress));
      setDisplayedPoints(Math.round(ptsStart + (currentPoints - ptsStart) * easeOutProgress));

      if (frame >= totalFrames) {
        clearInterval(counterInterval);
        setDisplayedPercentage(Math.round(percentage));
        setDisplayedPoints(currentPoints);
      }
    }, frameRate);

    return () => clearInterval(counterInterval);
  // eslint-disable-next-line react-hooks/exhaustive-deps -- displayed* are only the animation start values; listing them would restart the tween every tick
  }, [currentPoints, percentage]);

  const gaugeColor = percentage >= 100 ? 'var(--secondary)' : 'var(--primary)';

  return (
    <div
      className="radial-gauge-container panel"
      role="img"
      aria-label={`${currentPoints} of ${targetPoints} activity points counted`}
    >
      <svg className="radial-gauge-svg" viewBox="0 0 140 140" style={{ overflow: 'visible' }}>
        <circle
          className="radial-gauge-background-circle"
          cx="70"
          cy="70"
          r={radius}
          strokeWidth="10"
          fill="transparent"
        />
        <Motion.circle
          className="radial-gauge-progress-circle"
          cx="70"
          cy="70"
          r={radius}
          strokeWidth="10"
          fill="transparent"
          strokeDasharray={circumference}
          style={{
            stroke: gaugeColor,
          }}
          strokeLinecap="round"
          transform="rotate(-90 70 70)"
          initial={{ strokeDashoffset: circumference }}
          animate={{ strokeDashoffset: strokeOffset }}
          transition={{ duration: 1.2, ease: "easeOut" }}
        />
        <text
          x="70"
          y="78"
          textAnchor="middle"
          fontSize="24"
          fill="var(--text-primary)"
          className="gauge-percentage-text"
          style={{ fontWeight: 800 }}
        >
          {displayedPercentage}%
        </text>
      </svg>
      <div className="gauge-info">
        <p className="gauge-label">{label}</p>
        <p className="gauge-points" style={{ fontWeight: 800, fontSize: '1.8rem' }}>
          {displayedPoints} / {targetPoints.toLocaleString()} points
        </p>
      </div>
    </div>
  );
}